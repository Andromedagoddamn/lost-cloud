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

@MainActor
final class PlayerStore: ObservableObject {
    enum RepeatMode: String, CaseIterable {
        case off, all, one
    }

    @Published private(set) var current: Track?
    @Published private(set) var isPlaying = false
    let clock = PlaybackClock()
    private(set) var elapsed: Double = 0 {
        didSet { clock.elapsed = elapsed }
    }
    @Published private(set) var duration: Double = 0
    @Published private(set) var queue: [Track] = []
    @Published var shuffle = false {
        didSet {
            if shuffle != oldValue { resetShuffle() }
        }
    }
    @Published var repeatMode: RepeatMode = .off
    @Published private(set) var offlineIDs: Set<String> = []
    @Published private(set) var offlineTracks: [Track] = []
    @Published private(set) var downloadingIDs: Set<String> = []
    @Published var errorMessage: String?

    /// Exact playback clock for display; reading it does not publish or persist updates.
    var displayPosition: Double {
        guard pendingSeek == nil, player.currentItem != nil else { return elapsed }
        let value = player.currentTime().seconds
        return value.isFinite ? max(0, value) : elapsed
    }

    private let player = AVPlayer()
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
    private var equalizerTask: Task<Void, Never>?
    private var lastSavedSecond = -1
    private let playbackKey = "lostcloud.native.playback"

    private struct SavedPlayback: Codable {
        let server: String
        let track: Track
        let position: Double
    }

    private var timeObserver: Any?
    private var timeControlObserver: NSKeyValueObservation?
    private var itemStatusObserver: NSKeyValueObservation?
    private var itemDurationObserver: NSKeyValueObservation?
    private var notifications: [NSObjectProtocol] = []
    private var remoteTargets: [(MPRemoteCommand, Any)] = []

    private struct OfflineEntry: Codable {
        let id: String
        let audioFile: String
        let artworkFile: String?
        let track: Track?
    }

    private struct DownloadJob {
        let id: UUID
        let task: Task<Void, Never>
    }

    private var offlineEntries: [String: OfflineEntry] = [:]
    private var offlineArtworkURLs: [String: URL] = [:]
    private var downloads: [String: DownloadJob] = [:]
    private let offlineDirectory: URL

    init() {
        let support = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
        offlineDirectory = support.appendingPathComponent("LostCloudOffline", isDirectory: true)
        loadOfflineIndex()
        installPlayerObservers()
        installRemoteCommands()
    }

    deinit {
        artworkTask?.cancel()
        equalizerTask?.cancel()
        for job in downloads.values { job.task.cancel() }
        if let timeObserver = timeObserver { player.removeTimeObserver(timeObserver) }
        for observer in notifications { NotificationCenter.default.removeObserver(observer) }
        for (command, target) in remoteTargets { command.removeTarget(target) }
        MPNowPlayingInfoCenter.default().nowPlayingInfo = nil
    }

    /// Starts track in the supplied order. If it is absent, it is prepended.
    func play(_ track: Track, within tracks: [Track], using store: LibraryStore) {
        audioEndpoint = store.url("/api/audio")
        serverURL = store.serverURL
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
        startTrack(at: index)
    }

    /// Restores the last track without starting audio automatically.
    func restore(using store: LibraryStore) {
        guard current == nil, let data = UserDefaults.standard.data(forKey: playbackKey),
              let saved = try? JSONDecoder().decode(SavedPlayback.self, from: data),
              saved.server == store.serverURL.absoluteString else { return }
        audioEndpoint = store.url("/api/audio")
        serverURL = store.serverURL
        queue = [saved.track]
        queueIndex = 0
        current = saved.track
        elapsed = max(0, saved.position)
        duration = Self.validDuration(saved.track.duration) ?? 0
        itemGeneration = UUID()
        guard let endpoint = audioEndpoint else { return }
        let source = offlineAudioURL(for: saved.track.id) ?? streamURL(saved.track.id, endpoint: endpoint)
        let item = AVPlayerItem(url: source)
        player.replaceCurrentItem(with: item)
        observe(item)
        loadArtwork(for: saved.track, generation: itemGeneration)
        seek(saved.position)
        updateNowPlaying()
    }

    private func persistPlayback() {
        guard let track = current, let server = serverURL else { return }
        let value = SavedPlayback(server: server.absoluteString, track: track, position: max(0, elapsed))
        if let data = try? JSONEncoder().encode(value) { UserDefaults.standard.set(data, forKey: playbackKey) }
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
        advance(automatically: false)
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
            startTrack(at: shuffleHistory[shufflePosition])
        } else if index > 0 {
            startTrack(at: index - 1)
        } else if repeatMode == .all && queue.count > 1 {
            startTrack(at: queue.count - 1)
        } else {
            seek(0)
        }
    }

    /// The neighboring item as the queue will play it; nil at an actual boundary.
    func swipeNeighbor(forward: Bool) -> Track? {
        guard let index = queueIndex, queue.indices.contains(index) else { return nil }
        let target: Int?
        if shuffle {
            if forward {
                target = shufflePosition + 1 < shuffleHistory.count ? shuffleHistory[shufflePosition + 1] : shuffleRemaining.last
            } else {
                target = shufflePosition > 0 ? shuffleHistory[shufflePosition - 1] : nil
            }
        } else if forward {
            target = index + 1 < queue.count ? index + 1 : (repeatMode == .all && queue.count > 1 ? 0 : nil)
        } else {
            target = index > 0 ? index - 1 : (repeatMode == .all && queue.count > 1 ? queue.count - 1 : nil)
        }
        guard let target = target, queue.indices.contains(target), target != index else { return nil }
        return queue[target]
    }

    func swipeToNeighbor(forward: Bool) {
        guard swipeNeighbor(forward: forward) != nil else { return }
        let wasPlaying = isPlaying
        if forward { advance(automatically: false) }
        else if shuffle {
            shufflePosition -= 1
            startTrack(at: shuffleHistory[shufflePosition])
        } else if let index = queueIndex {
            startTrack(at: index > 0 ? index - 1 : queue.count - 1)
        }
        if !wasPlaying { pause() }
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
        guard player.currentItem != nil, seconds.isFinite else { return }
        // Keep CMTime's integer representation in range even for malformed input.
        let target = min(1_000_000_000, max(0, duration > 0 ? min(seconds, duration) : seconds))
        reachedEnd = duration > 0 && target >= duration
        elapsed = target
        persistPlayback()
        let token = UUID()
        pendingSeek = token
        player.seek(to: CMTime(seconds: target, preferredTimescale: 600), toleranceBefore: .zero, toleranceAfter: .zero) { [weak self] _ in
            Task { @MainActor [weak self] in
                guard let self = self, self.pendingSeek == token else { return }
                self.pendingSeek = nil
                let position = self.player.currentTime().seconds
                if position.isFinite { self.elapsed = max(0, position) }
                self.updateNowPlaying()
            }
        }
        updateNowPlaying()
    }

    /// Downloads a complete, locally playable copy. Errors are exposed in errorMessage.
    /// Multiple requests for the same track share one job.
    func download(_ track: Track, using store: LibraryStore) async {
        if isOffline(track) { return }
        if let job = downloads[track.id] {
            await job.task.value
            return
        }
        errorMessage = nil
        let jobID = UUID()
        let endpoint = store.url("/api/audio")
        let source = audioURL(track.id, endpoint: endpoint)
        let cover = artworkURL(track, baseURL: store.serverURL)
        let directory = offlineDirectory
        let id = track.id
        let stage = FileManager.default.temporaryDirectory.appendingPathComponent(
            "LostCloud-download-\(UUID().uuidString)", isDirectory: true
        )
        let task = Task { [weak self] in
            defer {
                try? FileManager.default.removeItem(at: stage)
                if let self = self, self.downloads[id]?.id == jobID {
                    self.downloads.removeValue(forKey: id)
                    self.downloadingIDs.remove(id)
                }
            }
            do {
                let entry = try await Self.prepareDownload(track: track, source: source, cover: cover, stage: stage)
                try Task.checkCancellation()
                guard let self = self, self.downloads[id]?.id == jobID else { return }
                let destination = directory.appendingPathComponent(Self.fileKey(id), isDirectory: true)
                if FileManager.default.fileExists(atPath: destination.path) {
                    try FileManager.default.removeItem(at: destination)
                }
                try FileManager.default.moveItem(at: stage, to: destination)
                self.offlineEntries[id] = entry
                self.offlineArtworkURLs[id] = Self.cachedArtworkURL(entry, folder: destination)
                self.offlineIDs.insert(id)
                self.updateOfflineTracks()
            } catch is CancellationError {
                // Removing a track or cancelling its download is not an error.
            } catch {
                guard let self = self, self.downloads[id]?.id == jobID, !Task.isCancelled else { return }
                self.errorMessage = "Не удалось сохранить трек: \(error.localizedDescription)"
            }
        }
        downloads[track.id] = DownloadJob(id: jobID, task: task)
        downloadingIDs.insert(track.id)
        await task.value
    }

    func isOffline(_ track: Track) -> Bool {
        offlineIDs.contains(track.id)
    }

    /// Optional local cover for offline views; nil when artwork could not be saved.
    func offlineArtworkURL(for track: Track) -> URL? {
        offlineArtworkURLs[track.id]
    }

    private static func cachedArtworkURL(_ entry: OfflineEntry, folder: URL) -> URL? {
        guard let filename = entry.artworkFile else { return nil }
        let file = folder.appendingPathComponent(filename)
        guard fileSize(file) > 0, var components = URLComponents(url: file, resolvingAgainstBaseURL: false) else { return nil }
        // A fresh cache identity avoids stale covers after removing and re-downloading a track.
        components.fragment = UUID().uuidString
        return components.url
    }

    func removeOffline(_ track: Track) {
        // A cancelled or superseded job must never recreate a copy after removal.
        downloads.removeValue(forKey: track.id)?.task.cancel()
        downloadingIDs.remove(track.id)
        let directory = offlineDirectory.appendingPathComponent(Self.fileKey(track.id), isDirectory: true)
        do {
            if FileManager.default.fileExists(atPath: directory.path) {
                try FileManager.default.removeItem(at: directory)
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

    // MARK: Playback and queue

    private func startTrack(at index: Int) {
        guard queue.indices.contains(index), let endpoint = audioEndpoint else { return }
        let track = queue[index]
        queueIndex = index
        current = track
        elapsed = 0
        duration = Self.validDuration(track.duration) ?? 0
        reachedEnd = false
        pendingSeek = nil
        itemGeneration = UUID()
        let source = offlineAudioURL(for: track.id) ?? streamURL(track.id, endpoint: endpoint)
        let item = AVPlayerItem(url: source)
        itemStatusObserver = nil
        itemDurationObserver = nil
        player.replaceCurrentItem(with: item)
        observe(item)
        loadArtwork(for: track, generation: itemGeneration)
        errorMessage = nil
        persistPlayback()
        updateNowPlaying()
        resume()
    }

    private func resume() {
        guard player.currentItem != nil else { return }
        if interrupted {
            resumeAfterInterruption = true
            return
        }
        if player.currentItem?.status == .failed, let index = queueIndex {
            startTrack(at: index)
            return
        }
        do {
            let session = AVAudioSession.sharedInstance()
            // Karaoke temporarily owns a play-and-record session; leave it intact
            // when the user resumes or advances to the next track.
            if session.category != .playAndRecord {
                try session.setCategory(.playback, mode: .default)
            }
            try session.setActive(true)
            if reachedEnd {
                reachedEnd = false
                elapsed = 0
                player.seek(to: .zero)
            }
            wantsPlayback = true
            isPlaying = true
            player.play()
            updateNowPlaying()
        } catch {
            wantsPlayback = false
            isPlaying = false
            errorMessage = "Не удалось начать воспроизведение: \(error.localizedDescription)"
            updateNowPlaying()
        }
    }

    private func pause() {
        resumeAfterInterruption = false
        wantsPlayback = false
        player.pause()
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
    }

    private func advance(automatically: Bool) {
        guard let index = queueIndex, queue.indices.contains(index) else { return }
        if automatically && repeatMode == .one {
            reachedEnd = false
            elapsed = 0
            player.seek(to: .zero)
            resume()
            return
        }
        let nextIndex: Int?
        if shuffle {
            if shufflePosition + 1 < shuffleHistory.count {
                shufflePosition += 1
                nextIndex = shuffleHistory[shufflePosition]
            } else {
                if shuffleRemaining.isEmpty && repeatMode == .all {
                    shuffleRemaining = queue.indices.filter { $0 != index }.shuffled()
                    if shuffleRemaining.isEmpty { shuffleRemaining = [index] }
                }
                if let chosen = shuffleRemaining.popLast() {
                    shuffleHistory.append(chosen)
                    shufflePosition = shuffleHistory.count - 1
                    nextIndex = chosen
                } else {
                    nextIndex = nil
                }
            }
        } else if index + 1 < queue.count {
            nextIndex = index + 1
        } else {
            nextIndex = repeatMode == .all ? 0 : nil
        }
        if let nextIndex = nextIndex {
            startTrack(at: nextIndex)
        } else if automatically {
            reachedEnd = true
            pause()
            if duration > 0 { elapsed = duration }
            updateNowPlaying()
        }
    }

    private static func validDuration(_ value: Double?) -> Double? {
        guard let value = value, value.isFinite, value > 0 else { return nil }
        return value
    }

    // MARK: Player observations and interruptions

    private func installPlayerObservers() {
        timeObserver = player.addPeriodicTimeObserver(
            forInterval: CMTime(seconds: 0.5, preferredTimescale: 600), queue: .main
        ) { [weak self] _ in
            Task { @MainActor [weak self] in
                guard let self = self, self.player.currentItem != nil, self.pendingSeek == nil else { return }
                let value = self.player.currentTime().seconds
                if value.isFinite {
                    self.elapsed = max(0, value)
                    let checkpoint = Int(self.elapsed) / 5
                    if checkpoint != self.lastSavedSecond {
                        self.lastSavedSecond = checkpoint
                        self.persistPlayback()
                    }
                }
                self.updateNowPlaying()
            }
        }
        timeControlObserver = player.observe(\.timeControlStatus, options: [.new]) { [weak self] _, _ in
            Task { @MainActor [weak self] in
                guard let self = self else { return }
                self.isPlaying = self.wantsPlayback && self.player.timeControlStatus != .paused
                self.updateNowPlaying()
            }
        }
        let center = NotificationCenter.default
        notifications.append(center.addObserver(forName: .lostCloudEqualizerChanged, object: nil, queue: .main) { [weak self] _ in
            Task { @MainActor [weak self] in self?.scheduleEqualizerReload() }
        })
        notifications.append(center.addObserver(forName: .AVPlayerItemDidPlayToEndTime, object: nil, queue: .main) { [weak self] note in
            let item = note.object as? AVPlayerItem
            Task { @MainActor [weak self] in
                guard let self = self, let item = item, self.player.currentItem === item else { return }
                self.advance(automatically: true)
            }
        })
        notifications.append(center.addObserver(forName: .AVPlayerItemFailedToPlayToEndTime, object: nil, queue: .main) { [weak self] note in
            let item = note.object as? AVPlayerItem
            let message = (note.userInfo?[AVPlayerItemFailedToPlayToEndTimeErrorKey] as? Error)?.localizedDescription
            Task { @MainActor [weak self] in
                guard let self = self, let item = item, self.player.currentItem === item else { return }
                self.playbackFailed(message ?? item.error?.localizedDescription)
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

    private func observe(_ item: AVPlayerItem) {
        itemStatusObserver = item.observe(\.status, options: [.initial, .new]) { [weak self, weak item] _, _ in
            Task { @MainActor [weak self, weak item] in
                guard let self = self, let item = item, self.player.currentItem === item else { return }
                if item.status == .failed { self.playbackFailed(item.error?.localizedDescription) }
            }
        }
        itemDurationObserver = item.observe(\.duration, options: [.initial, .new]) { [weak self, weak item] _, _ in
            Task { @MainActor [weak self, weak item] in
                guard let self = self, let item = item, self.player.currentItem === item else { return }
                if let value = Self.validDuration(item.duration.seconds) {
                    self.duration = value
                    self.updateNowPlaying()
                }
            }
        }
    }

    private func playbackFailed(_ message: String?) {
        pause()
        errorMessage = "Ошибка воспроизведения: \(message ?? "аудиофайл недоступен или не поддерживается")"
    }

    private func handleInterruption(_ rawType: UInt?, options: UInt) {
        guard let rawType = rawType, let type = AVAudioSession.InterruptionType(rawValue: rawType) else { return }
        switch type {
        case .began:
            interrupted = true
            resumeAfterInterruption = wantsPlayback
            wantsPlayback = false
            player.pause()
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

    // MARK: Lock screen and remote controls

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
        guard let track = current else { return }
        var info: [String: Any] = [
            MPMediaItemPropertyTitle: track.title,
            MPMediaItemPropertyArtist: track.artist,
            MPNowPlayingInfoPropertyElapsedPlaybackTime: elapsed,
            MPNowPlayingInfoPropertyPlaybackRate: player.rate,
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
        artworkTask = Task { [weak self] in
            guard let image = await ArtworkLoader.image(local: local, remote: remote),
                  !Task.isCancelled, let self, self.itemGeneration == generation else { return }
            self.artwork = MPMediaItemArtwork(boundsSize: image.size) { _ in image }
            self.updateNowPlaying()
        }
    }

    // MARK: Persistent offline audio

    private func loadOfflineIndex() {
        let manager = FileManager.default
        do {
            try manager.createDirectory(at: offlineDirectory, withIntermediateDirectories: true)
            var directory = offlineDirectory
            var values = URLResourceValues()
            values.isExcludedFromBackup = true
            try? directory.setResourceValues(values)
            let entries = try manager.contentsOfDirectory(at: offlineDirectory, includingPropertiesForKeys: nil)
            for folder in entries where !folder.lastPathComponent.hasPrefix(".") {
                let manifest = folder.appendingPathComponent("manifest.json")
                guard let data = try? Data(contentsOf: manifest),
                      let entry = try? JSONDecoder().decode(OfflineEntry.self, from: data),
                      folder.lastPathComponent == Self.fileKey(entry.id),
                      entry.track.map({ $0.id == entry.id }) ?? true,
                      Self.safeFilename(entry.audioFile, prefix: "audio"),
                      entry.artworkFile.map({ Self.safeFilename($0, prefix: "artwork") }) ?? true,
                      Self.fileSize(folder.appendingPathComponent(entry.audioFile)) > 0 else { continue }
                offlineEntries[entry.id] = entry
                offlineArtworkURLs[entry.id] = Self.cachedArtworkURL(entry, folder: folder)
            }
            offlineIDs = Set(offlineEntries.keys)
            updateOfflineTracks()
        } catch {
            errorMessage = "Не удалось открыть локальное хранилище: \(error.localizedDescription)"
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

    private static func prepareDownload(track: Track, source: URL, cover: URL?, stage: URL) async throws -> OfflineEntry {
        let manager = FileManager.default
        try manager.createDirectory(at: stage, withIntermediateDirectories: true)
        let (temporary, response) = try await URLSession.shared.download(from: source)
        try Task.checkCancellation()
        guard Self.goodResponse(response) else { throw OfflineError.badResponse((response as? HTTPURLResponse)?.statusCode) }
        guard Self.fileSize(temporary) > 0 else { throw OfflineError.emptyFile }
        let suffix = Self.audioExtension(response)
        let audioFile = suffix.isEmpty ? "audio" : "audio.\(suffix)"
        let audio = stage.appendingPathComponent(audioFile)
        try manager.moveItem(at: temporary, to: audio)
        let asset = AVURLAsset(url: audio)
        guard try await asset.load(.isPlayable) else { throw OfflineError.unsupportedAudio }
        try Task.checkCancellation()

        var coverFile: String?
        if let cover = cover {
            do {
                var request = URLRequest(url: cover)
                request.timeoutInterval = 10
                let (temporaryCover, coverResponse) = try await URLSession.shared.download(for: request)
                if Self.goodResponse(coverResponse), Self.fileSize(temporaryCover) > 0,
                   Self.fileSize(temporaryCover) <= 8_000_000,
                   UIImage(contentsOfFile: temporaryCover.path) != nil {
                    try manager.moveItem(at: temporaryCover, to: stage.appendingPathComponent("artwork"))
                    coverFile = "artwork"
                }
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

    private static func fileKey(_ id: String) -> String {
        SHA256.hash(data: Data(id.utf8)).map { String(format: "%02x", $0) }.joined()
    }

    private static func safeFilename(_ filename: String, prefix: String) -> Bool {
        !filename.isEmpty && (filename == prefix || filename.hasPrefix(prefix + ".")) &&
            filename.rangeOfCharacter(from: CharacterSet(charactersIn: "/\\")) == nil && filename != "." && filename != ".."
    }

    private static func fileSize(_ url: URL) -> UInt64 {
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

    private func streamURL(_ id: String, endpoint: URL) -> URL {
        let base = audioURL(id, endpoint: endpoint)
        guard UserDefaults.standard.bool(forKey: "lostcloud.eq.enabled") else { return base }
        let text = UserDefaults.standard.string(forKey: "lostcloud.eq.gains") ?? "0,0,0,0,0"
        let values = text.split(separator: ",").compactMap { Int($0) }
        guard values.count == 5, values.allSatisfy({ (-12...12).contains($0) }), values.contains(where: { $0 != 0 }),
              var components = URLComponents(url: base, resolvingAgainstBaseURL: false) else { return base }
        components.queryItems = [URLQueryItem(name: "eq", value: values.map(String.init).joined(separator: ","))]
        return components.url ?? base
    }

    private func scheduleEqualizerReload() {
        equalizerTask?.cancel()
        guard let track = current, offlineAudioURL(for: track.id) == nil, let endpoint = audioEndpoint else { return }
        let source = streamURL(track.id, endpoint: endpoint)
        let generation = itemGeneration
        equalizerTask = Task { [weak self] in
            do {
                try await Task.sleep(nanoseconds: 600_000_000)
                if source.query != nil {
                    var request = URLRequest(url: source)
                    request.httpMethod = "HEAD"
                    let (_, response) = try await URLSession.shared.data(for: request)
                    guard Self.goodResponse(response) else { throw OfflineError.badResponse((response as? HTTPURLResponse)?.statusCode) }
                }
                try Task.checkCancellation()
                guard let self = self, self.itemGeneration == generation, self.current?.id == track.id else { return }
                let position = self.elapsed
                let shouldPlay = self.wantsPlayback
                let item = AVPlayerItem(url: source)
                self.itemStatusObserver = nil
                self.itemDurationObserver = nil
                self.player.replaceCurrentItem(with: item)
                self.observe(item)
                self.seek(position)
                if shouldPlay { self.player.play() }
            } catch is CancellationError {
            } catch {
                guard let self = self, self.itemGeneration == generation else { return }
                self.errorMessage = "Не удалось применить эквалайзер: \(error.localizedDescription)"
            }
        }
    }

    private func artworkURL(_ track: Track, baseURL: URL) -> URL? {
        guard let value = track.artworkURL, !value.isEmpty,
              let url = URL(string: value, relativeTo: baseURL)?.absoluteURL,
              let scheme = url.scheme?.lowercased(), scheme == "http" || scheme == "https" else { return nil }
        return url
    }
}
