import AVFoundation
import Combine
import CryptoKit
import Foundation
import MediaPlayer
import UIKit

/// The library supplies track metadata; offlineIDs describes audio saved on this device,
/// independently of Track.downloaded (which describes the server's copy).
@MainActor
final class PlaybackClock: ObservableObject {
    @Published var elapsed: Double = 0
}

/// Ultra-lightweight 1-bit observable so the root TabView never re-renders on
/// play/pause/skip/download/auto-cache changes.
@MainActor
final class PlaybackPresence: ObservableObject {
    @Published var hasCurrent = false
}

/// Scoped row-indicator observable watched ONLY by the ~12 visible list cells,
/// never by the 1,500-row List parent.
@MainActor
final class PlaybackRowState: ObservableObject {
    @Published var currentID: String?
    @Published var isPlaying = false
    @Published var offlineIDs: Set<String> = []
    @Published var downloadingIDs: Set<String> = []
}

/// Encapsulates a single AVPlayer deck (active, pre-rolled standby, or outgoing crossfade).
private final class PlaybackDeck: @unchecked Sendable {
    let id = UUID()
    let player = AVPlayer()
    let meter = LCPlaybackMeter()
    let track: Track
    let isDirect: Bool
    var stream: AudioStream?
    var mixTask: Task<Void, Never>?
    var prerolled = false

    var fadeBoundary: Any?
    var timeObserver: Any?
    var timeControlObserver: NSKeyValueObservation?
    var statusObserver: NSKeyValueObservation?
    var durationObserver: NSKeyValueObservation?
    var standbyStatusObserver: NSKeyValueObservation?
    private var tornDown = false

    init(track: Track, isDirect: Bool, stream: AudioStream?) {
        self.track = track
        self.isDirect = isDirect
        self.stream = stream
    }

    deinit {
        teardown()
    }

    func clearFadeBoundary() {
        if let fadeBoundary {
            player.removeTimeObserver(fadeBoundary)
            self.fadeBoundary = nil
        }
    }

    func detachActiveObservers() {
        clearFadeBoundary()
        if let timeObserver {
            player.removeTimeObserver(timeObserver)
            self.timeObserver = nil
        }
        timeControlObserver?.invalidate()
        timeControlObserver = nil
        statusObserver?.invalidate()
        statusObserver = nil
        durationObserver?.invalidate()
        durationObserver = nil
    }

    func teardown() {
        guard !tornDown else { return }
        tornDown = true
        mixTask?.cancel()
        mixTask = nil
        standbyStatusObserver?.invalidate()
        standbyStatusObserver = nil
        detachActiveObservers()
        player.pause()
        stream = nil
        let dying = player
        DispatchQueue.global(qos: .utility).async {
            dying.replaceCurrentItem(with: nil)
        }
    }
}

@MainActor
final class PlayerStore: ObservableObject {
    typealias RepeatMode = PlaybackRepeatMode

    let presence = PlaybackPresence()
    let rowState = PlaybackRowState()

    @Published private(set) var current: Track? {
        didSet {
            let has = current != nil
            if presence.hasCurrent != has { presence.hasCurrent = has }
            let id = current?.id
            if rowState.currentID != id { rowState.currentID = id }
        }
    }
    @Published private(set) var isPlaying = false {
        didSet {
            if rowState.isPlaying != isPlaying { rowState.isPlaying = isPlaying }
        }
    }
    let clock = PlaybackClock()
    private(set) var elapsed: Double = 0 {
        didSet {
            if elapsed == 0 || abs(clock.elapsed - elapsed) >= 0.20 {
                clock.elapsed = elapsed
            }
        }
    }
    @Published private(set) var duration: Double = 0
    @Published private(set) var queue: [Track] = []
    @Published var shuffle = false {
        didSet {
            guard !isRestoring, shuffle != oldValue else { return }
            resetShuffle()
            refreshLookahead()
            persistQueueSnapshot()
        }
    }
    @Published var repeatMode: RepeatMode = .off {
        didSet {
            guard !isRestoring, repeatMode != oldValue else { return }
            ensureShuffleBuffer()
            refreshLookahead()
            persistQueueSnapshot()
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
            }
            guard clamped != oldValue else { return }
            if clamped == 0 && oldValue > 0 {
                UserDefaults.standard.set(oldValue, forKey: PlaybackSettings.lastCrossfadeKey)
            }
            UserDefaults.standard.set(clamped, forKey: PlaybackSettings.crossfadeKey)
            if let activeDeck { scheduleFadeBoundary(for: activeDeck) }
        }
    }
    @Published var preloadEnabled: Bool {
        didSet {
            UserDefaults.standard.set(preloadEnabled, forKey: PlaybackSettings.preloadKey)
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
    @Published private(set) var offlineIDs: Set<String> = [] {
        didSet {
            if rowState.offlineIDs != offlineIDs { rowState.offlineIDs = offlineIDs }
        }
    }
    @Published private(set) var offlineTracks: [Track] = []
    @Published private(set) var downloadingIDs: Set<String> = [] {
        didSet {
            if rowState.downloadingIDs != downloadingIDs { rowState.downloadingIDs = downloadingIDs }
        }
    }
    @Published var errorMessage: String?

    /// Exact playback clock for display; reading it does not publish or persist updates.
    var displayPosition: Double {
        guard pendingSeek == nil, let deck = activeDeck, deck.player.currentItem != nil else { return elapsed }
        let value = deck.player.currentTime().seconds
        return value.isFinite ? max(0, value) : elapsed
    }

    private var activeDeck: PlaybackDeck?
    private var standbyDeck: PlaybackDeck?
    private var outgoingDeck: PlaybackDeck?

    private var fadeTimer: DispatchSourceTimer?
    private var fadeStartedAt: TimeInterval = 0
    private var fadeDuration: Double = 0
    private var outgoingStartVolume: Float = 1.0
    private var fadeIsCrossfade = false

    private var preloadTask: Task<Void, Never>?
    private var deferredStartTask: Task<Void, Never>?
    private var lastTrackStartWall: TimeInterval = 0
    private var audioSessionActive = false
    private var snapshotWorkItem: DispatchWorkItem?
    private var nowPlayingWorkItem: DispatchWorkItem?
    private var preloadStreams: [String: AudioStream] = [:]
    private var preloadWaiters: [String: [CheckedContinuation<Void, Never>]] = [:]
    private var preloadFailedIDs: Set<String> = []

    private var audioEndpoint: URL?
    private var serverURL: URL?
    private var queueIndex: Int?
    private var shuffleHistory: [Int] = []
    private var shufflePosition = 0
    private var shuffleRemaining: [Int] = []
    private var wantsPlayback = false
    private var reachedEnd = false
    private var interrupted = false
    private var resumeAfterInterruption = false
    private var itemGeneration = UUID()
    private var pendingSeek: UUID?
    private var artwork: MPMediaItemArtwork?
    private var artworkTask: Task<Void, Never>?
    // Explicit downloads continue if the user skips to another song.
    private var pinnedStreams: [String: AudioStream] = [:]
    private var pendingPins: Set<String> = []
    private var restoredPosition: Double?
    private var automaticSizes: [String: Int64] = [:]
    private var lastUse: [String: Date] = [:]
    @Published private(set) var automaticBytes: Int64 = 0
    private static let audioLimit: Int64 = 2 * 1024 * 1024 * 1024
    private var lastSavedSecond = -1
    private let playbackKey = "lostcloud.native.playback"
    private var isRestoring = false
    private let sessionWriterQueue = DispatchQueue(label: "LostCloud.playback.session", qos: .utility)

    private struct SavedPlayback: Codable, Sendable {
        let server: String
        let track: Track
        let position: Double
    }

    private var notifications: [NSObjectProtocol] = []
    private var remoteTargets: [(MPRemoteCommand, Any)] = []
    private weak var library: LibraryStore?
    private var librarySubscription: AnyCancellable?
    private var savingRemoteTrackIDs: Set<String> = []

    private struct OfflineEntry: Codable, Sendable {
        let id: String
        let audioFile: String
        let artworkFile: String?
        let track: Track?
        var automatic: Bool? = nil
    }

    private struct DownloadJob {
        let id: UUID
        let task: Task<Void, Never>
    }

    private var offlineEntries: [String: OfflineEntry] = [:]
    private var offlineArtworkURLs: [String: URL] = [:]
    private var downloads: [String: DownloadJob] = [:]
    private var offlineDirectory: URL
    private var offlineLoadTask: Task<Void, Never>?

    init(server: URL) {
        let defaults = UserDefaults.standard
        if defaults.object(forKey: PlaybackSettings.crossfadeKey) != nil {
            crossfadeSeconds = PlaybackSettings.clampCrossfade(defaults.double(forKey: PlaybackSettings.crossfadeKey))
        } else {
            crossfadeSeconds = PlaybackSettings.defaultCrossfade
        }
        if defaults.object(forKey: PlaybackSettings.preloadKey) != nil {
            preloadEnabled = defaults.bool(forKey: PlaybackSettings.preloadKey)
        } else {
            preloadEnabled = true
        }

        let support = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
        let root = support.appendingPathComponent("LostCloudOffline", isDirectory: true)
        // Keep the 2.0 folder for the first server opened after upgrade.
        let key = "lostcloud.offline.originalServer"
        if defaults.string(forKey: key) == nil {
            defaults.set(server.absoluteString, forKey: key)
        }
        offlineDirectory = Self.directory(for: server, root: root)
        serverURL = server
        applyEqualizer()
        loadOfflineIndex()
        installNotifications()
        installRemoteCommands()
    }

    deinit {
        artworkTask?.cancel()
        preloadTask?.cancel()
        offlineLoadTask?.cancel()
        deferredStartTask?.cancel()
        snapshotWorkItem?.cancel()
        nowPlayingWorkItem?.cancel()
        fadeTimer?.cancel()
        activeDeck?.teardown()
        standbyDeck?.teardown()
        outgoingDeck?.teardown()
        for job in downloads.values { job.task.cancel() }
        for observer in notifications { NotificationCenter.default.removeObserver(observer) }
        for (command, target) in remoteTargets { command.removeTarget(target) }
        MPNowPlayingInfoCenter.default().nowPlayingInfo = nil
    }

    private static func directory(for server: URL, root: URL) -> URL {
        if UserDefaults.standard.string(forKey: "lostcloud.offline.originalServer") == server.absoluteString {
            return root
        }
        return root.deletingLastPathComponent().appendingPathComponent("LostCloudOffline-" + fileKey(server.absoluteString))
    }

    func switchServer(to server: URL) {
        guard serverURL != server else { return }
        pause()
        stopOutgoingFade(restoreActiveVolume: false)
        itemGeneration = UUID()
        pendingSeek = nil
        restoredPosition = nil
        artworkTask?.cancel()
        preloadTask?.cancel()
        preloadTask = nil
        deferredStartTask?.cancel()
        deferredStartTask = nil
        snapshotWorkItem?.cancel()
        snapshotWorkItem = nil
        nowPlayingWorkItem?.cancel()
        nowPlayingWorkItem = nil
        prunePreloadStreams(keeping: [])
        preloadFailedIDs.removeAll()
        activeDeck?.teardown()
        activeDeck = nil
        standbyDeck?.teardown()
        standbyDeck = nil
        pinnedStreams.removeAll()
        pendingPins.removeAll()
        savingRemoteTrackIDs.removeAll()
        MPNowPlayingInfoCenter.default().nowPlayingInfo = nil
        current = nil
        artwork = nil
        queue = []
        queueIndex = nil
        serverURL = server
        audioEndpoint = nil
        for job in downloads.values { job.task.cancel() }
        downloads.removeAll()
        downloadingIDs.removeAll()
        offlineEntries.removeAll()
        offlineArtworkURLs.removeAll()
        offlineIDs.removeAll()
        offlineTracks.removeAll()
        automaticSizes.removeAll()
        lastUse.removeAll()
        automaticBytes = 0
        let root = offlineDirectory.deletingLastPathComponent().appendingPathComponent("LostCloudOffline")
        offlineDirectory = Self.directory(for: server, root: root)
        loadOfflineIndex()
        updateNowPlaying()
    }

    /// Starts track in the supplied order. If it is absent, it is prepended.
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
        queue = newQueue
        queueIndex = index
        resetShuffle()
        startTrack(at: index, allowStandbyPromotion: true)
    }

    /// Restores the full queue, shuffle/repeat state, and last position without starting audio automatically.
    func restore(using store: LibraryStore) {
        guard current == nil else { return }
        let serverString = store.serverURL.absoluteString
        let checkpoint: SavedPlayback? = UserDefaults.standard.data(forKey: playbackKey)
            .flatMap { try? JSONDecoder().decode(SavedPlayback.self, from: $0) }
            .flatMap { $0.server == serverString ? $0 : nil }

        let sessionURL = Self.sessionFileURL(for: store.serverURL)
        let savedSession: QueueSessionSnapshot<Track>? = (try? Data(contentsOf: sessionURL))
            .flatMap { try? JSONDecoder().decode(QueueSessionSnapshot<Track>.self, from: $0) }
            .flatMap { session in
                guard session.server == serverString else { return nil }
                // The lightweight position checkpoint is written immediately.
                // The much larger queue file may still be one skip behind.
                guard let checkpoint else { return session.sanitized() }
                guard let index = session.queue.firstIndex(where: { $0.id == checkpoint.track.id }) else { return nil }
                return session.sanitized(preferredIndex: index)
            }

        guard savedSession != nil || checkpoint != nil else { return }

        switchServer(to: store.serverURL)
        audioEndpoint = store.url("/api/audio")
        serverURL = store.serverURL

        isRestoring = true
        defer { isRestoring = false }

        let track: Track
        if let session = savedSession {
            queue = session.queue
            queueIndex = session.queueIndex
            shuffle = session.shuffle
            repeatMode = session.repeatMode
            shuffleHistory = session.shuffleHistory
            shufflePosition = session.shufflePosition
            shuffleRemaining = session.shuffleRemaining
            track = session.queue[session.queueIndex]
        } else if let saved = checkpoint {
            track = saved.track
            queue = [track]
            queueIndex = 0
            resetShuffle()
        } else {
            return
        }
        current = track
        duration = Self.validDuration(track.duration) ?? 0
        elapsed = max(0, checkpoint?.position ?? 0)
        reachedEnd = duration > 0 && elapsed >= duration
        if reachedEnd { elapsed = duration }
        itemGeneration = UUID()
        // Restoring a paused session must not download a song on launch.
        restoredPosition = elapsed
        loadArtwork(for: track, generation: itemGeneration)
        updateNowPlaying()
    }

    private static func sessionFileURL(for server: URL) -> URL {
        let support = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
        let folder = support.appendingPathComponent("LostCloudPlayback", isDirectory: true)
        return folder.appendingPathComponent("session-\(fileKey(server.absoluteString)).json")
    }

    private func persistQueueSnapshot() {
        guard !isRestoring, let server = serverURL, let index = queueIndex, queue.indices.contains(index) else { return }
        snapshotWorkItem?.cancel()
        let item = DispatchWorkItem { [weak self] in
            guard let self, let currentServer = self.serverURL, currentServer == server,
                  let currentIndex = self.queueIndex, self.queue.indices.contains(currentIndex) else { return }
            let snapshot = QueueSessionSnapshot(
                server: currentServer.absoluteString,
                queue: self.queue,
                queueIndex: currentIndex,
                shuffle: self.shuffle,
                repeatMode: self.repeatMode,
                shuffleHistory: self.shuffleHistory,
                shufflePosition: self.shufflePosition,
                shuffleRemaining: self.shuffleRemaining
            )
            let url = Self.sessionFileURL(for: currentServer)
            self.sessionWriterQueue.async {
                let folder = url.deletingLastPathComponent()
                try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
                var excluded = folder
                var values = URLResourceValues()
                values.isExcludedFromBackup = true
                try? excluded.setResourceValues(values)
                if let data = try? JSONEncoder().encode(snapshot) {
                    try? data.write(to: url, options: [.atomic, .completeFileProtectionUntilFirstUserAuthentication])
                }
            }
        }
        snapshotWorkItem = item
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.8, execute: item)
    }

    private func scheduleNowPlayingUpdate(delay: TimeInterval = 0.14) {
        nowPlayingWorkItem?.cancel()
        let item = DispatchWorkItem { [weak self] in
            self?.updateNowPlaying()
        }
        nowPlayingWorkItem = item
        DispatchQueue.main.asyncAfter(deadline: .now() + delay, execute: item)
    }

    private func persistPlayback() {
        guard let track = current, let server = serverURL else { return }
        let value = SavedPlayback(server: server.absoluteString, track: track, position: max(0, elapsed))
        let key = playbackKey
        sessionWriterQueue.async {
            if let data = try? JSONEncoder().encode(value) {
                UserDefaults.standard.set(data, forKey: key)
            }
        }
    }

    func toggle() {
        if wantsPlayback || (interrupted && resumeAfterInterruption) {
            pause()
        } else {
            resume()
        }
    }

    /// A manual next ignores repeat-one; repeat-all wraps at the end.
    func next() {
        advance(automatically: false, autoplay: isPlaying || wantsPlayback)
    }

    /// Restarts the current track after three seconds; otherwise goes back in history.
    func previous() {
        guard let index = queueIndex, queue.indices.contains(index) else { return }
        if elapsed > 3 {
            seek(0)
            return
        }
        if shuffle {
            guard shufflePosition > 0 else { seek(0); return }
            shufflePosition -= 1
            startTrack(at: shuffleHistory[shufflePosition], allowStandbyPromotion: true, autoplay: isPlaying || wantsPlayback)
        } else if index > 0 {
            startTrack(at: index - 1, allowStandbyPromotion: true, autoplay: isPlaying || wantsPlayback)
        } else if repeatMode == .all && queue.count > 1 {
            startTrack(at: queue.count - 1, allowStandbyPromotion: true, autoplay: isPlaying || wantsPlayback)
        } else {
            seek(0)
        }
    }

    /// The neighboring item as the queue will play it; nil at an actual boundary.
    func swipeNeighbor(forward: Bool) -> Track? {
        guard let index = queueIndex, queue.indices.contains(index) else { return nil }
        ensureShuffleBuffer()
        let target: Int?
        if forward {
            target = QueuePlanner.peekNextIndex(
                currentIndex: index,
                queueCount: queue.count,
                shuffle: shuffle,
                repeatMode: repeatMode,
                automatically: false,
                history: shuffleHistory,
                position: shufflePosition,
                remaining: shuffleRemaining
            )
        } else if shuffle {
            target = shufflePosition > 0 ? shuffleHistory[shufflePosition - 1] : nil
        } else {
            target = index > 0 ? index - 1 : (repeatMode == .all && queue.count > 1 ? queue.count - 1 : nil)
        }
        guard let target = target, queue.indices.contains(target), target != index else { return nil }
        return queue[target]
    }

    func swipeToNeighbor(forward: Bool) {
        guard swipeNeighbor(forward: forward) != nil else { return }
        let wasPlaying = isPlaying || wantsPlayback
        if forward {
            advance(automatically: false, autoplay: wasPlaying)
        } else if shuffle {
            shufflePosition -= 1
            startTrack(at: shuffleHistory[shufflePosition], allowStandbyPromotion: true, autoplay: wasPlaying)
        } else if let index = queueIndex {
            startTrack(at: index > 0 ? index - 1 : queue.count - 1, allowStandbyPromotion: true, autoplay: wasPlaying)
        }
    }

    /// Makes a temporary shareable copy without changing the offline library.
    func shareAudioFile(_ track: Track, using store: LibraryStore) async throws -> URL {
        let manager = FileManager.default
        let directory = manager.temporaryDirectory.appendingPathComponent("LostCloud-share-" + UUID().uuidString, isDirectory: true)
        try manager.createDirectory(at: directory, withIntermediateDirectories: true)
        do {
            let source: URL
            let fileExtension: String
            if let local = offlineAudioURL(for: track.id) {
                source = local
                fileExtension = local.pathExtension
            } else {
                let (temporary, response) = try await URLSession.shared.download(from: audioURL(track.id, endpoint: store.url("/api/audio")))
                guard Self.goodResponse(response) else { throw OfflineError.badResponse((response as? HTTPURLResponse)?.statusCode) }
                guard Self.fileSize(temporary) > 0 else { throw OfflineError.emptyFile }
                source = temporary
                fileExtension = Self.audioExtension(response)
            }
            try Task.checkCancellation()
            let safeName = String((track.artist + " - " + track.title).map { "/\\:\n\r".contains($0) ? "_" : $0 }.prefix(120))
            let base = safeName.isEmpty ? "LostCloud" : safeName
            let destination = directory.appendingPathComponent(base).appendingPathExtension(fileExtension.isEmpty ? "audio" : fileExtension)
            try manager.copyItem(at: source, to: destination)
            guard try await AVURLAsset(url: destination).load(.isPlayable) else { throw OfflineError.unsupportedAudio }
            return destination
        } catch {
            try? manager.removeItem(at: directory)
            throw error
        }
    }

    func seek(_ seconds: Double) {
        guard (activeDeck?.player.currentItem != nil || restoredPosition != nil), seconds.isFinite else { return }
        // Seeking takes direct control of the current track, so end any overlapping crossfade.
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
        let token = UUID()
        pendingSeek = token
        deck.player.seek(to: CMTime(seconds: target, preferredTimescale: 600), toleranceBefore: .zero, toleranceAfter: .zero) { [weak self, weak deck] _ in
            Task { @MainActor [weak self, weak deck] in
                guard let self = self, self.pendingSeek == token else { return }
                self.pendingSeek = nil
                if let deck, self.activeDeck === deck {
                    let position = deck.player.currentTime().seconds
                    if position.isFinite { self.elapsed = max(0, position) }
                }
                self.updateNowPlaying()
            }
        }
        updateNowPlaying()
    }

    /// Downloads a complete, locally playable copy. Errors are exposed in errorMessage.
    /// Multiple requests for the same track share one job.
    func download(_ track: Track, using store: LibraryStore) async {
        let server = store.serverURL
        switchServer(to: server)
        await offlineLoadTask?.value
        guard !Task.isCancelled, store.serverURL == server, serverURL == server else { return }
        if isOffline(track) { pin(track); return }
        if let job = downloads[track.id] {
            pendingPins.insert(track.id)
            downloadingIDs.insert(track.id)
            await job.task.value
            return
        }
        if pinnedStreams[track.id] != nil { return }
        let candidates = [activeDeck, standbyDeck].compactMap { deck -> AudioStream? in
            guard let deck, deck.track.id == track.id else { return nil }
            return deck.stream
        }
        let stream = candidates.first(where: { $0.acceptsSave }) ?? preloadStreams[track.id]
        if let stream, stream.acceptsSave {
            pinnedStreams[track.id] = stream
            pendingPins.insert(track.id)
            downloadingIDs.insert(track.id)
            stream.warm()
            return
        }
        await save(track, endpoint: store.url("/api/audio"), server: store.serverURL, received: nil, automaticOverride: false)
    }

    private func save(
        _ track: Track,
        endpoint: URL,
        server: URL,
        received: (URL, HTTPURLResponse)?,
        automaticOverride: Bool? = nil
    ) async {
        defer { if let received { try? FileManager.default.removeItem(at: received.0) } }
        if isOffline(track) || serverURL != server { return }
        if let job = downloads[track.id] {
            await job.task.value
            return
        }
        let automatic = automaticOverride ?? (received != nil)
        if !automatic { errorMessage = nil }
        let jobID = UUID()
        let source = audioURL(track.id, endpoint: endpoint)
        let cover = artworkURL(track, baseURL: server)
        let directory = offlineDirectory
        let id = track.id
        let showSpinner = !automatic || pendingPins.contains(id)
        let stage = FileManager.default.temporaryDirectory.appendingPathComponent(
            "LostCloud-download-\(UUID().uuidString)", isDirectory: true
        )
        let task = Task { [weak self] in
            defer {
                try? FileManager.default.removeItem(at: stage)
                if let self = self, self.downloads[id]?.id == jobID {
                    self.pendingPins.remove(id)
                    self.downloads.removeValue(forKey: id)
                    self.downloadingIDs.remove(id)
                }
            }
            do {
                await self?.offlineLoadTask?.value
                try Task.checkCancellation()
                if self?.isOffline(track) == true {
                    if !automatic || self?.pendingPins.contains(id) == true { self?.pin(track) }
                    return
                }
                var entry = try await Self.prepareDownload(track: track, source: source, cover: cover, stage: stage, received: received)
                try Task.checkCancellation()
                guard let self = self, self.downloads[id]?.id == jobID else { return }
                let destination = directory.appendingPathComponent(Self.fileKey(id), isDirectory: true)
                let markAutomatic = automatic && !self.pendingPins.contains(id)
                let limit = Self.audioLimit
                let bytes: Int64 = try await Task.detached(priority: .utility) { [entry] in
                    let size = Int64(Self.fileSize(stage.appendingPathComponent(entry.audioFile)))
                    if markAutomatic {
                        guard size <= limit else { throw CancellationError() }
                        var autoEntry = entry
                        autoEntry.automatic = true
                        try JSONEncoder().encode(autoEntry).write(to: stage.appendingPathComponent("manifest.json"), options: .atomic)
                    }
                    if FileManager.default.fileExists(atPath: destination.path) {
                        try FileManager.default.removeItem(at: destination)
                    }
                    try FileManager.default.moveItem(at: stage, to: destination)
                    return size
                }.value
                try Task.checkCancellation()
                guard self.downloads[id]?.id == jobID else { return }
                if markAutomatic { entry.automatic = true }
                self.offlineEntries[id] = entry
                self.offlineArtworkURLs[id] = Self.cachedArtworkURL(entry, folder: destination)
                if entry.automatic == true {
                    self.automaticSizes[id] = bytes
                    self.lastUse[id] = Date()
                    // A manual save may have arrived while the file was being committed.
                    if self.pendingPins.contains(id) { self.pin(track) }
                    self.trimAutomatic(keeping: id)
                }
                self.offlineIDs.insert(id)
                self.updateOfflineTracks()
                self.offlineDidBecomeAvailable(trackID: id)
            } catch is CancellationError {
                // Removing a track or cancelling its download is not an error.
            } catch {
                guard let self = self, self.downloads[id]?.id == jobID, !Task.isCancelled else { return }
                if automatic && !self.pendingPins.contains(id) { return }
                self.errorMessage = "Не удалось сохранить трек: \(error.localizedDescription)"
            }
        }
        downloads[track.id] = DownloadJob(id: jobID, task: task)
        if showSpinner { downloadingIDs.insert(track.id) }
        await task.value
    }

    func isAutomatic(_ track: Track) -> Bool { automaticSizes[track.id] != nil }

    func pin(_ track: Track) {
        guard var entry = offlineEntries[track.id], entry.automatic == true else { return }
        entry.automatic = nil
        let file = offlineDirectory.appendingPathComponent(Self.fileKey(track.id)).appendingPathComponent("manifest.json")
        do {
            try JSONEncoder().encode(entry).write(to: file, options: .atomic)
            offlineEntries[track.id] = entry
            automaticSizes.removeValue(forKey: track.id)
            lastUse.removeValue(forKey: track.id)
            automaticBytes = automaticSizes.values.reduce(0, +)
        } catch { errorMessage = error.localizedDescription }
    }

    private func trimAutomatic(keeping id: String?) {
        var total = automaticSizes.values.reduce(0, +)
        automaticBytes = total
        if total > Self.audioLimit {
            let protectedIDs = Set([id, current?.id, standbyDeck?.track.id].compactMap { $0 })
            for (key, _) in lastUse.sorted(by: { $0.value < $1.value }) where !protectedIDs.contains(key) {
                guard let size = automaticSizes[key], let track = offlineEntries[key]?.track else { continue }
                removeOffline(track)
                if automaticSizes[key] == nil { total -= size }
                if total <= Self.audioLimit { break }
            }
        }
        automaticBytes = total
    }

    func clearAutomatic() {
        let manager = FileManager.default
        var discarded: [URL] = []
        for id in Array(automaticSizes.keys) {
            let from = offlineDirectory.appendingPathComponent(Self.fileKey(id))
            let trash = manager.temporaryDirectory.appendingPathComponent("lc-removed-" + UUID().uuidString)
            do {
                if manager.fileExists(atPath: from.path) {
                    try manager.moveItem(at: from, to: trash)
                    discarded.append(trash)
                }
                automaticSizes.removeValue(forKey: id)
                lastUse.removeValue(forKey: id)
                offlineEntries.removeValue(forKey: id)
                offlineArtworkURLs.removeValue(forKey: id)
                if standbyDeck?.track.id == id {
                    standbyDeck?.teardown()
                    standbyDeck = nil
                }
            } catch { errorMessage = error.localizedDescription }
        }
        automaticBytes = automaticSizes.values.reduce(0, +)
        offlineIDs = Set(offlineEntries.keys)
        updateOfflineTracks()
        Task.detached(priority: .utility) { [discarded] in
            for folder in discarded { try? FileManager.default.removeItem(at: folder) }
        }
    }

    func isOffline(_ track: Track) -> Bool {
        offlineIDs.contains(track.id)
    }

    /// Optional local cover for offline views; nil when artwork could not be saved.
    func offlineArtworkURL(for track: Track) -> URL? {
        offlineArtworkURLs[track.id]
    }

    nonisolated private static func cachedArtworkURL(_ entry: OfflineEntry, folder: URL) -> URL? {
        guard let filename = entry.artworkFile else { return nil }
        let file = folder.appendingPathComponent(filename)
        guard fileSize(file) > 0, var components = URLComponents(url: file, resolvingAgainstBaseURL: false) else { return nil }
        components.fragment = UUID().uuidString
        return components.url
    }

    func removeOffline(_ track: Track) {
        pinnedStreams.removeValue(forKey: track.id)
        pendingPins.remove(track.id)
        if preloadStreams.removeValue(forKey: track.id) != nil {
            resumePreloadWaiters(for: track.id)
        }
        if standbyDeck?.track.id == track.id {
            standbyDeck?.teardown()
            standbyDeck = nil
        }
        downloads.removeValue(forKey: track.id)?.task.cancel()
        downloadingIDs.remove(track.id)
        let directory = offlineDirectory.appendingPathComponent(Self.fileKey(track.id), isDirectory: true)
        do {
            if FileManager.default.fileExists(atPath: directory.path) {
                try FileManager.default.removeItem(at: directory)
            }
            if let bytes = automaticSizes.removeValue(forKey: track.id) {
                lastUse.removeValue(forKey: track.id)
                automaticBytes -= bytes
            }
            offlineEntries.removeValue(forKey: track.id)
            offlineArtworkURLs.removeValue(forKey: track.id)
            offlineIDs.remove(track.id)
            updateOfflineTracks()
            errorMessage = nil
        } catch {
            errorMessage = "Не удалось удалить локальную копию: \(error.localizedDescription)"
        }
    }

    // MARK: - Dual-Deck Playback, Crossfade & Gapless Handoff

    private func startTrack(at index: Int, allowStandbyPromotion: Bool, autoplay: Bool = true) {
        guard queue.indices.contains(index), let endpoint = audioEndpoint else { return }
        let track = queue[index]
        let now = ProcessInfo.processInfo.systemUptime
        let isRapidBurst = (now - lastTrackStartWall) < 0.35
        lastTrackStartWall = now

        deferredStartTask?.cancel()
        deferredStartTask = nil

        queueIndex = index
        current = track
        elapsed = 0
        reachedEnd = false
        pendingSeek = nil
        itemGeneration = UUID()
        errorMessage = nil

        // Fast path when swiping while paused: update metadata instantly without allocating
        // AVPlayer, touching AVAudioSession, or creating stream temp files.
        if !autoplay {
            stopOutgoingFade(restoreActiveVolume: false)
            if activeDeck != nil {
                activeDeck?.teardown()
                activeDeck = nil
            }
            if standbyDeck?.track.id != track.id {
                standbyDeck?.teardown()
                standbyDeck = nil
            }
            duration = Self.validDuration(track.duration) ?? 0
            restoredPosition = 0
            wantsPlayback = false
            isPlaying = false
            loadArtwork(for: track, generation: itemGeneration)
            persistPlayback()
            persistQueueSnapshot()
            scheduleNowPlayingUpdate()
            refreshLookahead()
            return
        }

        let hasReadyStandby = allowStandbyPromotion
            && standbyDeck?.track.id == track.id
            && standbyDeck?.player.currentItem != nil
            && standbyDeck?.player.currentItem?.status != .failed

        // During rapid swipes without a pre-warmed standby deck, update the UI at 120 fps
        // immediately and defer heavy AVPlayer/AudioStream startup until swiping settles (160 ms).
        if isRapidBurst && !hasReadyStandby {
            stopOutgoingFade(restoreActiveVolume: false)
            if let old = activeDeck {
                old.teardown()
                activeDeck = nil
            }
            standbyDeck?.teardown()
            standbyDeck = nil
            duration = Self.validDuration(track.duration) ?? 0
            restoredPosition = 0
            wantsPlayback = true
            isPlaying = true
            let generation = itemGeneration
            loadArtwork(for: track, generation: generation)
            persistPlayback()
            persistQueueSnapshot()
            scheduleNowPlayingUpdate()
            deferredStartTask = Task { @MainActor [weak self] in
                do { try await Task.sleep(nanoseconds: 160_000_000) } catch { return }
                guard let self, !Task.isCancelled, self.itemGeneration == generation,
                      self.wantsPlayback, self.audioEndpoint != nil else { return }
                // A seek during the debounce window updates restoredPosition.
                // Use the normal resume path to honor it and reuse any ready standby.
                self.deferredStartTask = nil
                self.resume()
            }
            return
        }

        // If an older track is currently playing, gently micro-fade it out over 65 ms
        // so manual skips never click mid-waveform while the new track starts immediately.
        let previousActive = activeDeck
        let shouldMicroFade = previousActive != nil && isPlaying && previousActive?.player.rate != 0

        stopOutgoingFade(restoreActiveVolume: false)
        activeDeck = nil

        let nextDeck: PlaybackDeck
        if hasReadyStandby, let standby = standbyDeck {
            standbyDeck = nil
            standby.standbyStatusObserver?.invalidate()
            standby.standbyStatusObserver = nil
            nextDeck = standby
        } else {
            standbyDeck?.teardown()
            standbyDeck = nil
            nextDeck = buildDeck(for: track, endpoint: endpoint, direct: false)
        }

        if shouldMicroFade, let previousActive {
            previousActive.detachActiveObservers()
            beginFade(outgoing: previousActive, duration: 0.065, isCrossfade: false)
        } else {
            previousActive?.teardown()
        }

        nextDeck.player.volume = 1.0
        activeDeck = nextDeck
        attachActiveObservers(to: nextDeck)

        let itemDur = nextDeck.player.currentItem.flatMap { Self.validDuration($0.duration.seconds) }
        duration = itemDur ?? Self.validDuration(track.duration) ?? 0
        restoredPosition = nil
        loadArtwork(for: track, generation: itemGeneration)
        persistPlayback()
        persistQueueSnapshot()
        resume()
        refreshLookahead()
    }

    private func resume() {
        deferredStartTask?.cancel()
        deferredStartTask = nil
        if let position = restoredPosition, let track = current, let endpoint = audioEndpoint {
            restoredPosition = nil
            let deck: PlaybackDeck
            if let standby = standbyDeck, standby.track.id == track.id,
               standby.player.currentItem != nil, standby.player.currentItem?.status != .failed {
                standbyDeck = nil
                standby.standbyStatusObserver?.invalidate()
                standby.standbyStatusObserver = nil
                deck = standby
            } else {
                deck = buildDeck(for: track, endpoint: endpoint, direct: false)
            }
            activeDeck?.teardown()
            activeDeck = deck
            attachActiveObservers(to: deck)
            if position > 0 && !reachedEnd { seek(position) }
            refreshLookahead()
        }
        guard let deck = activeDeck, deck.player.currentItem != nil else { return }
        if interrupted {
            resumeAfterInterruption = true
            return
        }
        if deck.player.currentItem?.status == .failed, let index = queueIndex {
            startTrack(at: index, allowStandbyPromotion: false)
            return
        }
        do {
            let session = AVAudioSession.sharedInstance()
            // Avoid redundant synchronous mediaserverd XPC calls on every track skip.
            if !audioSessionActive || (session.category != .playback && session.category != .playAndRecord) {
                if session.category != .playAndRecord {
                    try session.setCategory(.playback, mode: .default)
                }
                try session.setActive(true)
                audioSessionActive = true
            }
            if reachedEnd {
                reachedEnd = false
                elapsed = 0
                deck.player.seek(to: .zero)
            }
            if outgoingDeck == nil {
                deck.player.volume = 1.0
            }
            wantsPlayback = true
            isPlaying = true
            deck.player.play()
            updateNowPlaying()
        } catch {
            audioSessionActive = false
            wantsPlayback = false
            isPlaying = false
            errorMessage = "Не удалось начать воспроизведение: \(error.localizedDescription)"
            updateNowPlaying()
        }
    }

    private func pause() {
        deferredStartTask?.cancel()
        deferredStartTask = nil
        resumeAfterInterruption = false
        wantsPlayback = false
        stopOutgoingFade(restoreActiveVolume: true)
        activeDeck?.player.pause()
        isPlaying = false
        persistPlayback()
        updateNowPlaying()
    }

    private func resetShuffle() {
        guard let index = queueIndex, queue.indices.contains(index) else {
            shuffleHistory = []
            shuffleRemaining = []
            shufflePosition = 0
            return
        }
        shuffleHistory = [index]
        shufflePosition = 0
        shuffleRemaining = queue.indices.filter { $0 != index }.shuffled()
        ensureShuffleBuffer()
    }

    private func ensureShuffleBuffer() {
        guard shuffle, let index = queueIndex, queue.indices.contains(index) else { return }
        QueuePlanner.ensureShuffleLookahead(
            currentIndex: index,
            queueCount: queue.count,
            repeatMode: repeatMode,
            history: shuffleHistory,
            position: shufflePosition,
            remaining: &shuffleRemaining
        )
    }

    /// Commits queue movement one step forward and returns the target queue index.
    private func consumeNextQueueIndex(automatically: Bool) -> Int? {
        guard let index = queueIndex, queue.indices.contains(index) else { return nil }
        if automatically && repeatMode == .one {
            return index
        }
        ensureShuffleBuffer()
        if shuffle {
            if shufflePosition + 1 < shuffleHistory.count {
                shufflePosition += 1
                return shuffleHistory[shufflePosition]
            }
            if shuffleRemaining.isEmpty && repeatMode == .all {
                shuffleRemaining = queue.indices.filter { $0 != index }.shuffled()
                if shuffleRemaining.isEmpty { shuffleRemaining = [index] }
            }
            if let chosen = shuffleRemaining.popLast() {
                shuffleHistory.append(chosen)
                shufflePosition = shuffleHistory.count - 1
                ensureShuffleBuffer()
                return chosen
            }
            return nil
        } else if index + 1 < queue.count {
            return index + 1
        } else {
            return repeatMode == .all ? 0 : nil
        }
    }

    private func advance(automatically: Bool, autoplay: Bool = true) {
        guard let index = queueIndex, queue.indices.contains(index) else { return }
        if automatically && repeatMode == .one {
            if standbyDeck?.track.id == queue[index].id, standbyDeck?.player.currentItem != nil {
                startTrack(at: index, allowStandbyPromotion: true, autoplay: autoplay)
            } else {
                stopOutgoingFade(restoreActiveVolume: true)
                reachedEnd = false
                elapsed = 0
                activeDeck?.player.seek(to: .zero)
                if autoplay { resume() }
                refreshLookahead()
            }
            return
        }
        if let nextIndex = consumeNextQueueIndex(automatically: automatically) {
            startTrack(at: nextIndex, allowStandbyPromotion: true, autoplay: autoplay)
        } else if automatically {
            stopOutgoingFade(restoreActiveVolume: true)
            reachedEnd = true
            pause()
            if duration > 0 { elapsed = duration }
            updateNowPlaying()
        }
    }

    /// Smoothly overlaps the ending track with the pre-warmed next track using an equal-power curve.
    // The quarter-second UI clock cannot resolve short overlaps. AVPlayer
    // calls this observer as playback crosses the requested media time.
    private func scheduleFadeBoundary(for deck: PlaybackDeck) {
        deck.clearFadeBoundary()
        let overlap = CrossfadeMath.effectiveDuration(configured: crossfadeSeconds, trackDuration: duration)
        guard overlap > 0 else { return }
        let start = duration - overlap
        let time = CMTime(seconds: start, preferredTimescale: 60_000)
        deck.fadeBoundary = deck.player.addBoundaryTimeObserver(forTimes: [NSValue(time: time)], queue: .main) {
            [weak self, weak deck] in
            Task { @MainActor [weak self, weak deck] in
                guard let self, let deck, self.activeDeck === deck else { return }
                let position = deck.player.currentTime().seconds
                guard position.isFinite, position >= start - 0.001 else { return }
                self.beginCrossfadeIfReady(at: max(start, position))
            }
        }
    }

    private func beginCrossfadeIfReady(at position: Double) {
        guard wantsPlayback, isPlaying, outgoingDeck == nil, pendingSeek == nil,
              let outgoing = activeDeck, let currentIdx = queueIndex, queue.indices.contains(currentIdx),
              let endpoint = audioEndpoint else { return }

        guard CrossfadeMath.shouldBeginCrossfade(position: position, duration: duration, configured: crossfadeSeconds) else {
            return
        }

        ensureShuffleBuffer()
        guard let peekedIndex = QueuePlanner.peekNextIndex(
            currentIndex: currentIdx,
            queueCount: queue.count,
            shuffle: shuffle,
            repeatMode: repeatMode,
            automatically: true,
            history: shuffleHistory,
            position: shufflePosition,
            remaining: shuffleRemaining
        ), queue.indices.contains(peekedIndex) else {
            return
        }

        // For repeat-one on an uncached stream still downloading, wait for natural loop boundary.
        if peekedIndex == currentIdx && standbyDeck == nil && !isOffline(queue[peekedIndex]) {
            return
        }

        guard let committedIndex = consumeNextQueueIndex(automatically: true),
              queue.indices.contains(committedIndex) else { return }
        let nextTrack = queue[committedIndex]

        let incoming: PlaybackDeck
        if let standby = standbyDeck,
           standby.track.id == nextTrack.id,
           standby.player.currentItem != nil,
           standby.player.currentItem?.status != .failed {
            standbyDeck = nil
            standby.standbyStatusObserver?.invalidate()
            standby.standbyStatusObserver = nil
            incoming = standby
        } else {
            standbyDeck?.teardown()
            standbyDeck = nil
            incoming = buildDeck(for: nextTrack, endpoint: endpoint, direct: false)
        }

        let effective = CrossfadeMath.effectiveDuration(configured: crossfadeSeconds, trackDuration: duration)
        let remaining = max(PlaybackSettings.crossfadeStep, min(effective, duration - position))

        outgoing.detachActiveObservers()
        incoming.player.volume = 0
        activeDeck = incoming
        attachActiveObservers(to: incoming)

        queueIndex = committedIndex
        current = nextTrack
        elapsed = 0
        let incomingDur = incoming.player.currentItem.flatMap { Self.validDuration($0.duration.seconds) }
        duration = incomingDur ?? Self.validDuration(nextTrack.duration) ?? 0
        reachedEnd = false
        pendingSeek = nil
        itemGeneration = UUID()
        loadArtwork(for: nextTrack, generation: itemGeneration)
        persistPlayback()
        persistQueueSnapshot()

        beginFade(outgoing: outgoing, duration: remaining, isCrossfade: true)
        incoming.player.play()
        updateNowPlaying()
        refreshLookahead()
    }

    private func beginFade(outgoing: PlaybackDeck, duration: Double, isCrossfade: Bool) {
        fadeTimer?.cancel()
        fadeTimer = nil
        outgoingDeck?.teardown()

        outgoingDeck = outgoing
        outgoingStartVolume = max(0.01, outgoing.player.volume)
        fadeDuration = max(PlaybackSettings.crossfadeStep, duration)
        fadeStartedAt = ProcessInfo.processInfo.systemUptime
        fadeIsCrossfade = isCrossfade

        let timer = DispatchSource.makeTimerSource(queue: .main)
        let interval = max(1, min(10, Int(fadeDuration * 1000 / 10)))
        timer.schedule(deadline: .now(), repeating: .milliseconds(interval), leeway: .microseconds(500))
        timer.setEventHandler { [weak self] in
            self?.stepFade()
        }
        fadeTimer = timer
        timer.resume()
    }

    private var fadeProgress: Double {
        let now = ProcessInfo.processInfo.systemUptime
        return min(1.0, max(0.0, (now - fadeStartedAt) / fadeDuration))
    }

    /// Pulled only by the visible liquid control. No per-frame PlayerStore publications.
    func takeTransitionLevels() -> (current: Double, next: Double, progress: Double?) {
        guard isPlaying, let activeDeck else { return (0, 0, nil) }
        let active = activeDeck.meter.takeLevel()
        guard fadeIsCrossfade, let outgoingDeck else { return (Double(active), 0, nil) }
        let progress = fadeProgress
        let gains = fadeCurves.gains(progress: progress)
        return (Double(outgoingDeck.meter.takeLevel() * outgoingStartVolume * gains.outgoing),
                Double(active * gains.incoming), progress)
    }

    private func stepFade() {
        let progress = fadeProgress

        if fadeIsCrossfade {
            let gains = fadeCurves.gains(progress: progress)
            outgoingDeck?.player.volume = outgoingStartVolume * gains.outgoing
            activeDeck?.player.volume = gains.incoming
        } else {
            outgoingDeck?.player.volume = outgoingStartVolume * Float(1.0 - progress)
        }

        if progress >= 1.0 {
            stopOutgoingFade(restoreActiveVolume: true)
        }
    }

    private func stopOutgoingFade(restoreActiveVolume: Bool) {
        fadeTimer?.cancel()
        fadeTimer = nil
        outgoingDeck?.teardown()
        outgoingDeck = nil
        fadeIsCrossfade = false
        if restoreActiveVolume {
            activeDeck?.player.volume = 1.0
        }
    }

    // MARK: - Standby Pre-warming & 3-Track Sequential Preloading

    private func refreshLookahead() {
        guard let currentIdx = queueIndex, queue.indices.contains(currentIdx), let endpoint = audioEndpoint else {
            standbyDeck?.teardown()
            standbyDeck = nil
            preloadTask?.cancel()
            preloadTask = nil
            prunePreloadStreams(keeping: [])
            return
        }

        ensureShuffleBuffer()
        // Drop an obsolete standby deck right away, but defer constructing the new
        // standby AVPlayer + AudioStream until swiping settles so rapid paging stays 120 fps.
        let expectedNextID: String? = QueuePlanner.peekNextIndex(
            currentIndex: currentIdx,
            queueCount: queue.count,
            shuffle: shuffle,
            repeatMode: repeatMode,
            automatically: true,
            history: shuffleHistory,
            position: shufflePosition,
            remaining: shuffleRemaining
        ).flatMap { queue.indices.contains($0) ? queue[$0].id : nil }
        if let existing = standbyDeck, existing.track.id != expectedNextID {
            existing.teardown()
            standbyDeck = nil
        }
        schedulePreload(currentIndex: currentIdx, endpoint: endpoint)
    }

    private func prepareStandbyDeck(currentIndex: Int, endpoint: URL) {
        guard let nextIdx = QueuePlanner.peekNextIndex(
            currentIndex: currentIndex,
            queueCount: queue.count,
            shuffle: shuffle,
            repeatMode: repeatMode,
            automatically: true,
            history: shuffleHistory,
            position: shufflePosition,
            remaining: shuffleRemaining
        ), queue.indices.contains(nextIdx) else {
            standbyDeck?.teardown()
            standbyDeck = nil
            return
        }

        let nextTrack = queue[nextIdx]
        // Creating even a paused AVPlayerItem can trigger network requests.
        guard preloadEnabled || isOffline(nextTrack) else { return }

        // Avoid opening a duplicate network stream against the currently streaming track in repeat-one;
        // once the active stream finishes caching to disk, `offlineDidBecomeAvailable` will build standby.
        if nextTrack.id == current?.id && !isOffline(nextTrack) {
            standbyDeck?.teardown()
            standbyDeck = nil
            return
        }

        if let existing = standbyDeck {
            if existing.track.id == nextTrack.id && existing.player.currentItem?.status != .failed {
                return
            }
            existing.teardown()
            standbyDeck = nil
        }

        let deck = buildDeck(for: nextTrack, endpoint: endpoint, direct: false, startWarmingStream: preloadEnabled)
        deck.player.volume = 0
        if let standbyItem = deck.player.currentItem {
            deck.standbyStatusObserver = standbyItem.observe(\.status, options: [.new]) { [weak self, weak deck, weak standbyItem] _, _ in
                Task { @MainActor [weak self, weak deck, weak standbyItem] in
                    guard let self, let deck, let item = standbyItem, self.standbyDeck === deck else { return }
                    if item.status == .failed && !deck.isDirect, let ep = self.audioEndpoint {
                        guard self.preloadEnabled else {
                            deck.teardown()
                            self.standbyDeck = nil
                            return
                        }
                        // Fallback to direct URL asset if byte-range loading failed on standby.
                        deck.teardown()
                        let fallback = self.buildDeck(for: nextTrack, endpoint: ep, direct: true, startWarmingStream: false)
                        fallback.player.volume = 0
                        self.standbyDeck = fallback
                    }
                }
            }
        }
        standbyDeck = deck
    }

    private func prerollStandbyIfApproachingTransition(remaining: Double) {
        let prerollWindow = max(3.0, crossfadeSeconds + 2.5)
        guard remaining <= prerollWindow,
              isPlaying, wantsPlayback,
              let standby = standbyDeck,
              !standby.prerolled,
              standby.player.rate == 0,
              standby.player.currentItem?.status == .readyToPlay else { return }
        standby.prerolled = true
        standby.player.preroll(atRate: 1.0) { _ in }
    }

    private func schedulePreload(currentIndex: Int, endpoint: URL) {
        preloadTask?.cancel()
        preloadTask = nil

        let upcomingIdx = QueuePlanner.upcomingIndices(
            currentIndex: currentIndex,
            queueCount: queue.count,
            shuffle: shuffle,
            repeatMode: repeatMode,
            history: shuffleHistory,
            position: shufflePosition,
            remaining: shuffleRemaining,
            limit: PlaybackSettings.preloadCount
        )
        let upcomingTracks = upcomingIdx.compactMap { queue.indices.contains($0) ? queue[$0] : nil }
        var allowedIDs = Set(upcomingTracks.map(\.id))
        if let standbyID = standbyDeck?.track.id { allowedIDs.insert(standbyID) }
        prunePreloadStreams(keeping: allowedIDs)

        guard !upcomingTracks.isEmpty, let server = serverURL else { return }
        preloadTask = Task { @MainActor [weak self] in
            // Debounce prevents AVPlayer/network churn when the user rapidly swipes covers.
            do { try await Task.sleep(nanoseconds: 420_000_000) } catch { return }
            guard let self, !Task.isCancelled, self.serverURL == server, self.queueIndex == currentIndex else { return }

            if self.wantsPlayback || self.isPlaying {
                self.prepareStandbyDeck(currentIndex: currentIndex, endpoint: endpoint)
            }

            guard self.preloadEnabled else { return }
            // Warm full-size covers for upcoming tracks (and immediate previous neighbor) for smooth swiping.
            for track in upcomingTracks {
                guard !Task.isCancelled, self.serverURL == server else { return }
                let local = self.offlineArtworkURL(for: track)
                let remote = self.artworkURL(track, baseURL: server)
                Task(priority: .utility) {
                    _ = await ArtworkLoader.image(local: local, remote: remote, pixels: 1024)
                }
            }

            guard self.wantsPlayback || self.isPlaying else { return }

            // Preload upcoming audio tracks sequentially (+1 -> +2 -> +3) so Track +1 gets
            // 100% of available bandwidth before Track +2 begins.
            for track in upcomingTracks {
                guard !Task.isCancelled, self.serverURL == server, self.preloadEnabled else { return }
                if self.isOffline(track) || self.downloads[track.id] != nil || self.preloadFailedIDs.contains(track.id) {
                    continue
                }
                if self.activeDeck?.track.id == track.id {
                    continue
                }
                await self.preloadSingleTrack(track, endpoint: endpoint, server: server)
            }
        }
    }

    private func preloadSingleTrack(_ track: Track, endpoint: URL, server: URL) async {
        guard !isOffline(track), serverURL == server else { return }

        let loader: AudioStream
        if let existing = preloadStreams[track.id] {
            loader = existing
        } else if let standby = standbyDeck, standby.track.id == track.id, let standbyStream = standby.stream, standbyStream.acceptsSave {
            preloadStreams[track.id] = standbyStream
            loader = standbyStream
        } else {
            guard let created = makeAudioStream(for: track, endpoint: endpoint, server: server, isPreload: true) else {
                return
            }
            preloadStreams[track.id] = created
            loader = created
        }

        loader.warm()

        guard preloadStreams[track.id] != nil else { return }
        await withCheckedContinuation { (continuation: CheckedContinuation<Void, Never>) in
            if self.preloadStreams[track.id] != nil {
                self.preloadWaiters[track.id, default: []].append(continuation)
            } else {
                continuation.resume()
            }
        }
    }

    private func prunePreloadStreams(keeping allowedIDs: Set<String>) {
        for id in Array(preloadStreams.keys) where !allowedIDs.contains(id) {
            preloadStreams.removeValue(forKey: id)
            resumePreloadWaiters(for: id)
        }
    }

    private func resumePreloadWaiters(for trackID: String) {
        guard let waiters = preloadWaiters.removeValue(forKey: trackID) else { return }
        for waiter in waiters {
            waiter.resume()
        }
    }

    private func offlineDidBecomeAvailable(trackID: String) {
        if preloadStreams.removeValue(forKey: trackID) != nil {
            resumePreloadWaiters(for: trackID)
        }
        // In repeat-one, once the playing track finishes caching to disk we can prepare its standby loop.
        if repeatMode == .one, current?.id == trackID, standbyDeck == nil,
           let idx = queueIndex, let ep = audioEndpoint {
            prepareStandbyDeck(currentIndex: idx, endpoint: ep)
        }
    }

    private static func validDuration(_ value: Double?) -> Double? {
        guard let value = value, value.isFinite, value > 0 else { return nil }
        return value
    }

    // MARK: - Deck Construction & Observers

    private func makeAudioStream(
        for track: Track,
        endpoint: URL,
        server: URL,
        isPreload: Bool
    ) -> AudioStream? {
        let source = audioURL(track.id, endpoint: endpoint)
        return try? AudioStream(source: source, onFailure: { [weak self] stream in
            Task { @MainActor [weak self] in
                await self?.streamFailed(track, server: server, endpoint: endpoint, stream: stream, isPreload: isPreload)
            }
        }, completion: { [weak self] stream, url, response in
            // Hard link before returning to the loader so a skip cannot
            // delete the completed bytes before the main actor sees them.
            let copy = url.deletingLastPathComponent().appendingPathComponent(UUID().uuidString)
            do { try FileManager.default.linkItem(at: url, to: copy) } catch {
                Task { @MainActor [weak self] in
                    await self?.streamFailed(track, server: server, endpoint: endpoint, stream: stream, isPreload: isPreload)
                }
                return
            }
            Task { @MainActor [weak self] in
                guard let self, self.serverURL == server else { try? FileManager.default.removeItem(at: copy); return }
                stream.acceptsSave = false
                if self.pinnedStreams[track.id] === stream { self.pinnedStreams.removeValue(forKey: track.id) }
                if self.preloadStreams[track.id] === stream {
                    self.preloadStreams.removeValue(forKey: track.id)
                    self.resumePreloadWaiters(for: track.id)
                }
                await self.save(track, endpoint: endpoint, server: server, received: (copy, response))
            }
        })
    }

    private func buildDeck(
        for track: Track,
        endpoint: URL,
        direct: Bool,
        startWarmingStream: Bool = false
    ) -> PlaybackDeck {
        let source = audioURL(track.id, endpoint: endpoint)
        let asset: AVURLAsset
        var deckStream: AudioStream?

        if !direct, let local = offlineAudioURL(for: track.id) {
            asset = AVURLAsset(url: local)
            if automaticSizes[track.id] != nil {
                lastUse[track.id] = Date()
                let folderPath = local.deletingLastPathComponent().path
                sessionWriterQueue.async {
                    try? FileManager.default.setAttributes([.modificationDate: Date()], ofItemAtPath: folderPath)
                }
            }
        } else if !direct, let existingPreload = preloadStreams[track.id] {
            deckStream = existingPreload
            asset = existingPreload.makeAsset()
            if startWarmingStream { existingPreload.warm() }
        } else if !direct, let server = serverURL,
                  downloads[track.id] == nil,
                  pinnedStreams[track.id] == nil,
                  !preloadFailedIDs.contains(track.id),
                  let loader = makeAudioStream(for: track, endpoint: endpoint, server: server, isPreload: startWarmingStream) {
            deckStream = loader
            if startWarmingStream {
                preloadStreams[track.id] = loader
                loader.warm()
            }
            asset = loader.makeAsset()
        } else {
            asset = AVURLAsset(url: source)
        }

        let item = AVPlayerItem(asset: asset)
        item.preferredForwardBufferDuration = 12
        let deck = PlaybackDeck(track: track, isDirect: direct, stream: deckStream)
        deck.player.replaceCurrentItem(with: item)
        deck.mixTask = Task { [weak deck, weak item] in
            guard let audio = try? await asset.loadTracks(withMediaType: .audio).first,
                  !Task.isCancelled, let deck, let item, deck.player.currentItem === item else { return }
            item.audioMix = LCMakeAudioMix(audio, deck.meter)
        }
        return deck
    }

    private func attachActiveObservers(to deck: PlaybackDeck) {
        deck.detachActiveObservers()

        deck.timeObserver = deck.player.addPeriodicTimeObserver(
            forInterval: CMTime(seconds: 0.25, preferredTimescale: 600), queue: .main
        ) { [weak self, weak deck] _ in
            Task { @MainActor [weak self, weak deck] in
                guard let self, let deck, self.activeDeck === deck,
                      deck.player.currentItem != nil, self.pendingSeek == nil else { return }
                let value = deck.player.currentTime().seconds
                guard value.isFinite else { return }
                let position = max(0, value)
                self.elapsed = position

                let checkpoint = Int(position) / 5
                if checkpoint != self.lastSavedSecond {
                    self.lastSavedSecond = checkpoint
                    self.persistPlayback()
                }

                if self.duration > 0 {
                    let remaining = max(0, self.duration - position)
                    self.prerollStandbyIfApproachingTransition(remaining: remaining)
                    self.beginCrossfadeIfReady(at: position)
                }
            }
        }

        deck.timeControlObserver = deck.player.observe(\.timeControlStatus, options: [.new]) { [weak self, weak deck] _, _ in
            Task { @MainActor [weak self, weak deck] in
                guard let self, let deck, self.activeDeck === deck else { return }
                let nowPlaying = self.wantsPlayback && deck.player.timeControlStatus != .paused
                if self.isPlaying != nowPlaying {
                    self.isPlaying = nowPlaying
                    self.updateNowPlaying()
                }
            }
        }

        if let item = deck.player.currentItem {
            deck.statusObserver = item.observe(\.status, options: [.initial, .new]) { [weak self, weak deck, weak item] _, _ in
                Task { @MainActor [weak self, weak deck, weak item] in
                    guard let self, let deck, let item,
                          self.activeDeck === deck, deck.player.currentItem === item else { return }
                    if item.status == .failed {
                        self.playbackFailed(item.error?.localizedDescription)
                    }
                }
            }
            deck.durationObserver = item.observe(\.duration, options: [.initial, .new]) { [weak self, weak deck, weak item] _, _ in
                Task { @MainActor [weak self, weak deck, weak item] in
                    guard let self, let deck, let item,
                          self.activeDeck === deck, deck.player.currentItem === item else { return }
                    if let value = Self.validDuration(item.duration.seconds), self.duration != value {
                        self.duration = value
                        self.updateNowPlaying()
                    }
                    self.scheduleFadeBoundary(for: deck)
                }
            }
        }
    }

    private func installNotifications() {
        let center = NotificationCenter.default
        notifications.append(center.addObserver(forName: .lostCloudEqualizerChanged, object: nil, queue: .main) { [weak self] _ in
            Task { @MainActor [weak self] in self?.applyEqualizer() }
        })
        notifications.append(center.addObserver(forName: .AVPlayerItemDidPlayToEndTime, object: nil, queue: .main) { [weak self] note in
            let item = note.object as? AVPlayerItem
            Task { @MainActor [weak self] in
                guard let self, let item else { return }
                if self.activeDeck?.player.currentItem === item {
                    guard self.wantsPlayback, !self.interrupted else { return }
                    self.advance(automatically: true)
                } else if self.outgoingDeck?.player.currentItem === item {
                    // Outgoing crossfade track ended naturally; release it while letting incoming finish its ramp.
                    self.outgoingDeck?.teardown()
                    self.outgoingDeck = nil
                }
            }
        })
        notifications.append(center.addObserver(forName: .AVPlayerItemFailedToPlayToEndTime, object: nil, queue: .main) { [weak self] note in
            let item = note.object as? AVPlayerItem
            let message = (note.userInfo?[AVPlayerItemFailedToPlayToEndTimeErrorKey] as? Error)?.localizedDescription
            Task { @MainActor [weak self] in
                guard let self, let item else { return }
                if self.activeDeck?.player.currentItem === item {
                    self.playbackFailed(message ?? item.error?.localizedDescription)
                } else if self.outgoingDeck?.player.currentItem === item {
                    self.stopOutgoingFade(restoreActiveVolume: true)
                }
            }
        })
        notifications.append(center.addObserver(forName: AVAudioSession.interruptionNotification, object: nil, queue: .main) { [weak self] note in
            let rawType = note.userInfo?[AVAudioSessionInterruptionTypeKey] as? UInt
            let rawOptions = note.userInfo?[AVAudioSessionInterruptionOptionKey] as? UInt ?? 0
            Task { @MainActor [weak self] in self?.handleInterruption(rawType, options: rawOptions) }
        })
        notifications.append(center.addObserver(forName: AVAudioSession.routeChangeNotification, object: nil, queue: .main) { [weak self] note in
            let rawReason = note.userInfo?[AVAudioSessionRouteChangeReasonKey] as? UInt
            Task { @MainActor [weak self] in
                if rawReason == AVAudioSession.RouteChangeReason.oldDeviceUnavailable.rawValue { self?.pause() }
            }
        })
    }

    private func playbackFailed(_ message: String?) {
        // A server without byte ranges or a full temporary volume should
        // still allow AVPlayer's direct streaming path.
        if let track = current, let endpoint = audioEndpoint, let deck = activeDeck,
           !deck.isDirect,
           (deck.stream != nil || (deck.player.currentItem?.asset as? AVURLAsset)?.url.isFileURL == true) {
            if deck.stream == nil && isAutomatic(track) { removeOffline(track) }
            let time = elapsed
            let play = wantsPlayback
            stopOutgoingFade(restoreActiveVolume: false)
            deck.teardown()
            let fallback = buildDeck(for: track, endpoint: endpoint, direct: true)
            activeDeck = fallback
            attachActiveObservers(to: fallback)
            seek(time)
            if play { fallback.player.play() }
            return
        }
        pause()
        errorMessage = "Ошибка воспроизведения: \(message ?? "аудиофайл недоступен или не поддерживается")"
    }

    private func handleInterruption(_ rawType: UInt?, options: UInt) {
        guard let rawType = rawType, let type = AVAudioSession.InterruptionType(rawValue: rawType) else { return }
        switch type {
        case .began:
            interrupted = true
            audioSessionActive = false
            resumeAfterInterruption = wantsPlayback
            wantsPlayback = false
            stopOutgoingFade(restoreActiveVolume: true)
            activeDeck?.player.pause()
            isPlaying = false
            updateNowPlaying()
        case .ended:
            interrupted = false
            let shouldResume = resumeAfterInterruption && AVAudioSession.InterruptionOptions(rawValue: options).contains(.shouldResume)
            resumeAfterInterruption = false
            if shouldResume { resume() }
        @unknown default:
            break
        }
    }

    func bindLibrary(_ store: LibraryStore) {
        library = store
        librarySubscription = store.$tracks
            .receive(on: DispatchQueue.main)
            .sink { [weak self] _ in
                self?.updateRemoteSaveState()
            }
        updateRemoteSaveState()
    }

    private func isSavedInLibrary(_ track: Track) -> Bool {
        savingRemoteTrackIDs.contains(track.id) || (library?.track(withID: track.id) != nil)
    }

    private func updateRemoteSaveState() {
        let like = MPRemoteCommandCenter.shared().likeCommand
        like.localizedTitle = "Сохранить"
        like.localizedShortTitle = "Сохранить"
        if let track = current {
            like.isEnabled = true
            like.isActive = isSavedInLibrary(track)
        } else {
            like.isEnabled = false
            like.isActive = false
        }
    }

    private func handleRemoteSave() {
        guard let track = current, let library else { return }
        guard !isSavedInLibrary(track) else {
            // Already saved in the archive; keep the star filled instead of deleting from the Lock Screen.
            updateRemoteSaveState()
            return
        }
        let server = library.serverURL
        savingRemoteTrackIDs.insert(track.id)
        updateRemoteSaveState()
        Task { [weak self, weak library] in
            guard let library, library.serverURL == server else { return }
            await library.save(track)
            guard let self, self.serverURL == server else { return }
            self.savingRemoteTrackIDs.remove(track.id)
            self.updateRemoteSaveState()
        }
    }

    // MARK: - Lock Screen & Remote Controls

    private func installRemoteCommands() {
        let center = MPRemoteCommandCenter.shared()
        func add(_ command: MPRemoteCommand, action: @escaping @MainActor (PlayerStore) -> Void) {
            command.isEnabled = true
            let target = command.addTarget { [weak self] _ in
                guard self != nil else { return .commandFailed }
                Task { @MainActor [weak self] in
                    if let self = self { action(self) }
                }
                return .success
            }
            remoteTargets.append((command, target))
        }
        add(center.playCommand) { $0.resume() }
        add(center.pauseCommand) { $0.pause() }
        add(center.togglePlayPauseCommand) { $0.toggle() }
        add(center.nextTrackCommand) { $0.next() }
        add(center.previousTrackCommand) { $0.previous() }
        add(center.likeCommand) { $0.handleRemoteSave() }
        center.likeCommand.localizedTitle = "Сохранить"
        center.likeCommand.localizedShortTitle = "Сохранить"
        center.likeCommand.isActive = false
        center.changePlaybackPositionCommand.isEnabled = true
        let target = center.changePlaybackPositionCommand.addTarget { [weak self] event in
            guard self != nil, let event = event as? MPChangePlaybackPositionCommandEvent else { return .commandFailed }
            let position = event.positionTime
            Task { @MainActor [weak self] in self?.seek(position) }
            return .success
        }
        remoteTargets.append((center.changePlaybackPositionCommand, target))
    }

    private func updateNowPlaying() {
        updateRemoteSaveState()
        guard let track = current else { return }
        let rate = activeDeck?.player.rate ?? 0
        var info: [String: Any] = [
            MPMediaItemPropertyTitle: track.title,
            MPMediaItemPropertyArtist: track.artist,
            MPNowPlayingInfoPropertyElapsedPlaybackTime: elapsed,
            MPNowPlayingInfoPropertyPlaybackRate: rate,
            MPNowPlayingInfoPropertyPlaybackQueueCount: queue.count
        ]
        if duration > 0 { info[MPMediaItemPropertyPlaybackDuration] = duration }
        if let index = queueIndex { info[MPNowPlayingInfoPropertyPlaybackQueueIndex] = index }
        if let artwork = artwork { info[MPMediaItemPropertyArtwork] = artwork }
        MPNowPlayingInfoCenter.default().nowPlayingInfo = info
    }

    private func loadArtwork(for track: Track, generation: UUID) {
        artworkTask?.cancel()
        artwork = nil
        let local = offlineArtworkURL(for: track)
        let remote = serverURL.flatMap { artworkURL(track, baseURL: $0) }
        guard local != nil || remote != nil else { return }
        // 512 px is Retina-crisp on Lock Screen and transfers 4x less data over MediaRemote XPC than 1024 px.
        if let cached = ArtworkLoader.cachedImage(local: local, remote: remote, pixels: 512) {
            artwork = MPMediaItemArtwork(boundsSize: cached.size) { _ in cached }
            updateNowPlaying()
            return
        }
        artworkTask = Task { [weak self] in
            guard let image = await ArtworkLoader.image(local: local, remote: remote, pixels: 512),
                  !Task.isCancelled, let self, self.itemGeneration == generation else { return }
            self.artwork = MPMediaItemArtwork(boundsSize: image.size) { _ in image }
            self.updateNowPlaying()
        }
    }

    // MARK: - Persistent Offline Audio

    private struct ScannedOfflineIndex: Sendable {
        let entries: [String: OfflineEntry]
        let artworkURLs: [String: URL]
        let automaticSizes: [String: Int64]
        let lastUse: [String: Date]
    }

    private func loadOfflineIndex() {
        offlineLoadTask?.cancel()
        let directory = offlineDirectory
        let targetServer = serverURL
        offlineLoadTask = Task { [weak self] in
            let scanned: ScannedOfflineIndex? = await Task.detached(priority: .userInitiated) {
                let manager = FileManager.default
                do {
                    try manager.createDirectory(at: directory, withIntermediateDirectories: true)
                    var dir = directory
                    var values = URLResourceValues()
                    values.isExcludedFromBackup = true
                    try? dir.setResourceValues(values)
                    let folders = try manager.contentsOfDirectory(at: directory, includingPropertiesForKeys: [.contentModificationDateKey])
                    var entries: [String: OfflineEntry] = [:]
                    var artworkURLs: [String: URL] = [:]
                    var autoSizes: [String: Int64] = [:]
                    var used: [String: Date] = [:]
                    let decoder = JSONDecoder()
                    for folder in folders where !folder.lastPathComponent.hasPrefix(".") {
                        if Task.isCancelled { return nil }
                        let manifest = folder.appendingPathComponent("manifest.json")
                        guard let data = try? Data(contentsOf: manifest),
                              let entry = try? decoder.decode(OfflineEntry.self, from: data),
                              folder.lastPathComponent == Self.fileKey(entry.id),
                              entry.track.map({ $0.id == entry.id }) ?? true,
                              Self.safeFilename(entry.audioFile, prefix: "audio"),
                              entry.artworkFile.map({ Self.safeFilename($0, prefix: "artwork") }) ?? true else { continue }
                        let audioSize = Self.fileSize(folder.appendingPathComponent(entry.audioFile))
                        guard audioSize > 0 else { continue }
                        if entry.automatic == true {
                            autoSizes[entry.id] = Int64(audioSize)
                            used[entry.id] = (try? folder.resourceValues(forKeys: [.contentModificationDateKey]))?.contentModificationDate ?? .distantPast
                        }
                        entries[entry.id] = entry
                        artworkURLs[entry.id] = Self.cachedArtworkURL(entry, folder: folder)
                    }
                    return ScannedOfflineIndex(entries: entries, artworkURLs: artworkURLs, automaticSizes: autoSizes, lastUse: used)
                } catch {
                    return nil
                }
            }.value
            guard !Task.isCancelled, let self, self.serverURL == targetServer, let scanned else { return }
            for (id, entry) in scanned.entries where self.offlineEntries[id] == nil {
                self.offlineEntries[id] = entry
                if let art = scanned.artworkURLs[id] { self.offlineArtworkURLs[id] = art }
                if let sz = scanned.automaticSizes[id] { self.automaticSizes[id] = sz }
                if let dt = scanned.lastUse[id] { self.lastUse[id] = dt }
            }
            self.trimAutomatic(keeping: nil)
            self.offlineIDs = Set(self.offlineEntries.keys)
            self.updateOfflineTracks()
        }
    }

    private func offlineAudioURL(for id: String) -> URL? {
        guard let entry = offlineEntries[id] else { return nil }
        let folder = offlineDirectory.appendingPathComponent(Self.fileKey(id), isDirectory: true)
        let url = folder.appendingPathComponent(entry.audioFile)
        return Self.fileSize(url) > 0 ? url : nil
    }

    private func updateOfflineTracks() {
        offlineTracks = offlineEntries.values.compactMap { $0.track }.sorted {
            let order = $0.title.localizedCaseInsensitiveCompare($1.title)
            return order == .orderedSame ? $0.id < $1.id : order == .orderedAscending
        }
    }

    private static func prepareDownload(track: Track, source: URL, cover: URL?, stage: URL, received: (URL, HTTPURLResponse)?) async throws -> OfflineEntry {
        let manager = FileManager.default
        try manager.createDirectory(at: stage, withIntermediateDirectories: true)
        let temporary: URL
        let response: URLResponse
        if let received {
            (temporary, response) = received
        } else {
            (temporary, response) = try await URLSession.shared.download(from: source)
            guard Self.goodResponse(response) else { throw OfflineError.badResponse((response as? HTTPURLResponse)?.statusCode) }
        }
        try Task.checkCancellation()
        guard Self.fileSize(temporary) > 0 else { throw OfflineError.emptyFile }
        let suffix = Self.audioExtension(response)
        let audioFile = suffix.isEmpty ? "audio" : "audio.\(suffix)"
        let audio = stage.appendingPathComponent(audioFile)
        try manager.moveItem(at: temporary, to: audio)
        let asset = AVURLAsset(url: audio)
        guard try await asset.load(.isPlayable) else { throw OfflineError.unsupportedAudio }
        try Task.checkCancellation()

        var coverFile: String?
        if let cover, let bytes = await ArtworkLoader.bytes(for: cover, localOnly: received != nil),
           bytes.count <= 8_000_000 {
            do {
                try bytes.write(to: stage.appendingPathComponent("artwork"), options: .atomic)
                coverFile = "artwork"
            } catch { /* Audio remains usable without cover art. */ }
        }
        try Task.checkCancellation()
        let entry = OfflineEntry(id: track.id, audioFile: audioFile, artworkFile: coverFile, track: track)
        try JSONEncoder().encode(entry).write(to: stage.appendingPathComponent("manifest.json"), options: .atomic)
        try manager.setAttributes([.protectionKey: FileProtectionType.completeUntilFirstUserAuthentication], ofItemAtPath: stage.path)
        for file in try manager.contentsOfDirectory(at: stage, includingPropertiesForKeys: nil) {
            try manager.setAttributes([.protectionKey: FileProtectionType.completeUntilFirstUserAuthentication], ofItemAtPath: file.path)
        }
        return entry
    }

    private enum OfflineError: LocalizedError {
        case badResponse(Int?), emptyFile, unsupportedAudio
        var errorDescription: String? {
            switch self {
            case .badResponse(let status): return status.map { "сервер ответил HTTP \($0)" } ?? "некорректный ответ сервера"
            case .emptyFile: return "пустой аудиофайл"
            case .unsupportedAudio: return "формат аудио не поддерживается устройством"
            }
        }
    }

    nonisolated private static func fileKey(_ id: String) -> String {
        SHA256.hash(data: Data(id.utf8)).map { String(format: "%02x", $0) }.joined()
    }

    nonisolated private static func safeFilename(_ filename: String, prefix: String) -> Bool {
        !filename.isEmpty && (filename == prefix || filename.hasPrefix(prefix + ".")) &&
            filename.rangeOfCharacter(from: CharacterSet(charactersIn: "/\\")) == nil && filename != "." && filename != ".."
    }

    nonisolated private static func fileSize(_ url: URL) -> UInt64 {
        let attributes = try? FileManager.default.attributesOfItem(atPath: url.path)
        guard attributes?[.type] as? FileAttributeType == .typeRegular else { return 0 }
        return (attributes?[.size] as? NSNumber)?.uint64Value ?? 0
    }

    private static func goodResponse(_ response: URLResponse) -> Bool {
        guard let response = response as? HTTPURLResponse else { return false }
        return response.statusCode == 200
    }

    private static func audioExtension(_ response: URLResponse) -> String {
        let nameExtension = (response.suggestedFilename as NSString?)?.pathExtension.lowercased() ?? ""
        let allowed = ["mp3", "m4a", "m4b", "mp4", "aac", "wav", "wave", "aif", "aiff", "caf", "flac", "ogg", "opus", "webm"]
        if allowed.contains(nameExtension) { return nameExtension }
        switch response.mimeType?.lowercased() {
        case "audio/mpeg", "audio/mp3": return "mp3"
        case "audio/mp4", "audio/x-m4a", "audio/m4a": return "m4a"
        case "video/mp4": return "mp4"
        case "audio/aac", "audio/aacp": return "aac"
        case "audio/wav", "audio/x-wav", "audio/wave", "audio/vnd.wave": return "wav"
        case "audio/aiff", "audio/x-aiff": return "aiff"
        case "audio/x-caf": return "caf"
        case "audio/flac", "audio/x-flac": return "flac"
        case "audio/ogg", "application/ogg": return "ogg"
        case "audio/opus": return "opus"
        case "audio/webm", "video/webm": return "webm"
        default: return ""
        }
    }

    private func audioURL(_ id: String, endpoint: URL) -> URL {
        var components = URLComponents(url: endpoint, resolvingAgainstBaseURL: false)!
        let allowed = CharacterSet(charactersIn: "ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789-._~")
        let encodedID = id.addingPercentEncoding(withAllowedCharacters: allowed) ?? ""
        components.percentEncodedPath = components.percentEncodedPath.trimmingCharacters(in: CharacterSet(charactersIn: "/"))
        components.percentEncodedPath = "/" + components.percentEncodedPath + "/" + encodedID
        return components.url!
    }

    private func streamFailed(_ track: Track, server: URL, endpoint: URL, stream: AudioStream, isPreload: Bool) async {
        stream.acceptsSave = false
        guard serverURL == server else { return }
        let wasPreloading = preloadStreams[track.id] === stream
        if wasPreloading {
            preloadStreams.removeValue(forKey: track.id)
            preloadFailedIDs.insert(track.id)
            resumePreloadWaiters(for: track.id)
        }
        if pinnedStreams[track.id] === stream {
            pinnedStreams.removeValue(forKey: track.id)
            await save(track, endpoint: endpoint, server: server, received: nil, automaticOverride: false)
        } else if wasPreloading && isPreload && preloadEnabled && !isOffline(track) {
            // If server lacked HTTP 206 byte ranges during preload, quietly cache via full download.
            await save(track, endpoint: endpoint, server: server, received: nil, automaticOverride: true)
        }
    }

    private func applyEqualizer() {
        let defaults = UserDefaults.standard
        let raw = defaults.string(forKey: "lostcloud.eq.gains") ?? ""
        let gains = raw.split(separator: ",").compactMap { Int32($0) }
        guard defaults.bool(forKey: "lostcloud.eq.enabled"), gains.count == 5 else {
            LCSetEqualizer(0, 0, 0, 0, 0)
            return
        }
        LCSetEqualizer(gains[0], gains[1], gains[2], gains[3], gains[4])
    }

    private func artworkURL(_ track: Track, baseURL: URL) -> URL? {
        guard let value = track.artworkURL, !value.isEmpty,
              let url = URL(string: value, relativeTo: baseURL)?.absoluteURL,
              let scheme = url.scheme?.lowercased(), scheme == "http" || scheme == "https" else { return nil }
        return url
    }
}
