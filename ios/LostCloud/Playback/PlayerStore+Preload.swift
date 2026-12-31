import AVFoundation
import Foundation

extension PlayerStore {
    // MARK: - Standby Pre-warming & Deduplicated Preloading

    func expectedAutomaticNextTrack() -> Track? {
        switch queueState.automaticAction(sleepTimer: sleepTimerOption) {
        case .advance(let entry), .repeatCurrent(let entry):
            return entry.item
        case .stop, .pauseForSleepTimer:
            return nil
        }
    }

    func refreshLookahead() {
        guard queueState.current != nil, let endpoint = audioEndpoint else {
            standbyDeck?.teardown()
            standbyDeck = nil
            preloadTask?.cancel()
            preloadTask = nil
            prunePreloadStreams(keeping: [])
            return
        }

        let expectedNextID = expectedAutomaticNextTrack()?.id
        if let existing = standbyDeck, existing.track.id != expectedNextID {
            existing.teardown()
            standbyDeck = nil
        }
        schedulePreload(queueVersion: queueState.version, endpoint: endpoint)
    }

    func prepareStandbyDeck(endpoint: URL) {
        guard let nextTrack = expectedAutomaticNextTrack() else {
            standbyDeck?.teardown()
            standbyDeck = nil
            return
        }

        guard preloadEnabled || isOffline(nextTrack) else {
            standbyDeck?.teardown()
            standbyDeck = nil
            return
        }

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
            deck.standbyStatusObserver = standbyItem.observe(\.status, options: [.initial, .new]) { [weak self, weak deck, weak standbyItem] _, _ in
                Task { @MainActor [weak self, weak deck, weak standbyItem] in
                    guard let self, let deck, let item = standbyItem, self.standbyDeck === deck else { return }
                    if item.status == .failed && !deck.isDirect, let ep = self.audioEndpoint {
                        guard self.preloadEnabled else {
                            deck.teardown()
                            self.standbyDeck = nil
                            return
                        }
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

    func prerollStandbyIfApproachingTransition(remaining: Double) {
        let prerollWindow = max(3.0, crossfadeSeconds + 2.5)
        guard remaining <= prerollWindow,
              isPlaying, wantsPlayback,
              sleepTimerOption != .endOfTrack,
              let standby = standbyDeck,
              !standby.prerolled,
              standby.player.rate == 0,
              standby.player.currentItem?.status == .readyToPlay else { return }
        standby.prerolled = true
        standby.player.preroll(atRate: 1.0) { _ in }
    }

    private func schedulePreload(queueVersion: Int, endpoint: URL) {
        preloadTask?.cancel()
        preloadTask = nil

        let upcomingTracks = queueState.upcomingPreloadItems(
            limit: preloadCount,
            sleepTimer: sleepTimerOption,
            resourceKey: \.id
        )
        var allowedIDs = Set(upcomingTracks.map(\.id))
        if let standbyID = standbyDeck?.track.id { allowedIDs.insert(standbyID) }
        prunePreloadStreams(keeping: allowedIDs)

        guard let server = serverURL else { return }
        let needsStandby = expectedAutomaticNextTrack() != nil
        guard needsStandby || !upcomingTracks.isEmpty else { return }

        preloadTask = Task { @MainActor [weak self] in
            do { try await Task.sleep(nanoseconds: 420_000_000) } catch { return }
            guard let self, !Task.isCancelled, self.serverURL == server, self.queueState.version == queueVersion else { return }

            if self.wantsPlayback || self.isPlaying {
                self.prepareStandbyDeck(endpoint: endpoint)
            }

            guard self.preloadEnabled else { return }

            async let covers: Void = self.warmCovers(upcomingTracks, server: server)
            await self.warmAudio(upcomingTracks, endpoint: endpoint, server: server, queueVersion: queueVersion)
            _ = await covers
        }
    }

    private func warmCovers(_ tracks: [Track], server: URL) async {
        for track in tracks.prefix(min(preloadCount, 5)) {
            guard !Task.isCancelled, serverURL == server, preloadEnabled else { return }
            let remote = APIQueryBuilder.resolveRemoteURL(track.artworkURL, relativeTo: server)
            _ = await ArtworkLoader.image(
                local: offlineArtworkURL(for: track),
                remote: remote,
                pixels: 1024,
                priority: .utility
            )
        }
    }

    private func warmAudio(_ tracks: [Track], endpoint: URL, server: URL, queueVersion: Int) async {
        guard wantsPlayback || isPlaying else { return }
        for track in tracks {
            guard !Task.isCancelled, serverURL == server, preloadEnabled,
                  queueState.version == queueVersion else { return }
            if isOffline(track) || offline.isDownloading(id: track.id)
                || preloadFailedIDs.contains(track.id) || activeDeck?.track.id == track.id { continue }
            await preloadSingleTrack(track, endpoint: endpoint, server: server)
        }
    }

    private func preloadSingleTrack(_ track: Track, endpoint: URL, server: URL) async {
        guard !isOffline(track), serverURL == server, preloadEnabled else { return }

        let loader: AudioStream
        if let existing = preloadStreams[track.id] {
            loader = existing
        } else if let standby = standbyDeck, standby.track.id == track.id, let standbyStream = standby.stream, standbyStream.acceptsSave {
            preloadStreams[track.id] = standbyStream
            loader = standbyStream
        } else {
            let created = makeAudioStream(for: track, endpoint: endpoint, server: server, isPreload: true)
            preloadStreams[track.id] = created
            loader = created
        }

        loader.warm()

        guard preloadStreams[track.id] != nil else { return }
        let waiterID = UUID()
        await withTaskCancellationHandler {
            await withCheckedContinuation { (continuation: CheckedContinuation<Void, Never>) in
                if Task.isCancelled || self.preloadStreams[track.id] == nil {
                    continuation.resume()
                } else {
                    self.preloadWaiters[track.id, default: [:]][waiterID] = continuation
                }
            }
        } onCancel: {
            Task { @MainActor [weak self] in
                self?.resumePreloadWaiter(trackID: track.id, waiterID: waiterID)
            }
        }
    }

    func prunePreloadStreams(keeping allowedIDs: Set<String>) {
        for id in Array(preloadStreams.keys) where !allowedIDs.contains(id) {
            preloadStreams.removeValue(forKey: id)
            resumePreloadWaiters(for: id)
        }
    }

    func resumePreloadWaiters(for trackID: String) {
        guard let waiters = preloadWaiters.removeValue(forKey: trackID) else { return }
        for continuation in waiters.values {
            continuation.resume()
        }
    }

    private func resumePreloadWaiter(trackID: String, waiterID: UUID) {
        guard let continuation = preloadWaiters[trackID]?.removeValue(forKey: waiterID) else { return }
        if preloadWaiters[trackID]?.isEmpty == true {
            preloadWaiters.removeValue(forKey: trackID)
        }
        continuation.resume()
    }

    func offlineDidBecomeAvailable(trackID: String) {
        if preloadStreams.removeValue(forKey: trackID) != nil {
            resumePreloadWaiters(for: trackID)
        }
        if expectedAutomaticNextTrack()?.id == trackID, standbyDeck == nil,
           let ep = audioEndpoint, wantsPlayback || isPlaying {
            prepareStandbyDeck(endpoint: ep)
        }
    }

    func makeAudioStream(
        for track: Track,
        endpoint: URL,
        server: URL,
        isPreload: Bool
    ) -> AudioStream {
        let source = OfflineAudioStore.audioURL(track.id, endpoint: endpoint)
        return AudioStream(source: source, onFailure: { [weak self] stream, error in
            Task { @MainActor [weak self] in
                await self?.streamFailed(track, server: server, endpoint: endpoint, stream: stream, error: error, isPreload: isPreload)
            }
        }, completion: { [weak self] stream, url, response in
            // Hard link before returning to the loader so a skip cannot delete completed bytes early.
            let copy = url.deletingLastPathComponent().appendingPathComponent(UUID().uuidString)
            do { try FileManager.default.linkItem(at: url, to: copy) } catch {
                Task { @MainActor [weak self] in
                    await self?.streamFailed(track, server: server, endpoint: endpoint, stream: stream, error: error,
                                             isPreload: isPreload, failedToCopy: true)
                }
                return
            }
            Task { @MainActor [weak self] in
                guard let self, self.serverURL == server else { try? FileManager.default.removeItem(at: copy); return }
                stream.acceptsSave = false
                _ = self.offline.clearPinnedStreamIfMatching(stream, for: track.id)
                if self.preloadStreams[track.id] === stream {
                    self.preloadStreams.removeValue(forKey: track.id)
                    self.resumePreloadWaiters(for: track.id)
                }
                await self.offline.save(track, endpoint: endpoint, server: server, received: (copy, response))
            }
        })
    }

    private func streamFailed(
        _ track: Track,
        server: URL,
        endpoint: URL,
        stream: AudioStream,
        error: Error,
        isPreload: Bool,
        failedToCopy: Bool = false
    ) async {
        stream.acceptsSave = false
        guard serverURL == server else { return }
        let wasPreloading = preloadStreams[track.id] === stream
        if wasPreloading {
            preloadStreams.removeValue(forKey: track.id)
            preloadFailedIDs.insert(track.id)
            resumePreloadWaiters(for: track.id)
        }
        // A failed hard link only affects saving. A terminal loader failure
        // invalidates its asset even if AVPlayerItem still says readyToPlay.
        if !failedToCopy {
            if standbyDeck?.stream === stream {
                standbyDeck?.teardown()
                standbyDeck = nil
            }
            if let deck = activeDeck, deck.stream === stream {
                playbackFailed(error.localizedDescription, deck: deck, generation: itemGeneration, server: server)
            }
        }
        if offline.clearPinnedStreamIfMatching(stream, for: track.id) {
            await offline.save(track, endpoint: endpoint, server: server, received: nil, automaticOverride: false)
        } else if wasPreloading && isPreload && preloadEnabled && !isOffline(track) {
            // Only fall back to full download when the server rejected byte ranges, not on offline/timeout errors.
            let code = (error as? URLError)?.code
            if code == .badServerResponse || code == .cancelled {
                await offline.save(track, endpoint: endpoint, server: server, received: nil, automaticOverride: true)
            }
        }
    }
}
