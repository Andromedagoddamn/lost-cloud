import AVFoundation
import Foundation

extension PlayerStore {
    // MARK: - Dual-Deck Playback, Crossfade & Gapless Handoff

    func startCurrentEntry(
        allowStandbyPromotion: Bool,
        autoplay: Bool,
        seekPosition: Double? = nil
    ) {
        guard let entry = queueState.current, let endpoint = audioEndpoint, let server = serverURL else { return }
        let track = entry.item
        let now = ProcessInfo.processInfo.systemUptime
        let isRapidBurst = (now - lastTrackStartWall) < 0.35
        lastTrackStartWall = now

        deferredStartTask?.cancel()
        deferredStartTask = nil

        syncQueueOutputs()
        elapsed = max(0, seekPosition ?? 0)
        reachedEnd = false
        pendingSeek = nil
        itemGeneration = UUID()
        errorMessage = nil
        loadingIndicatorTask?.cancel()
        loadingIndicatorTask = nil
        loadingIndicatorGeneration = nil
        showsLoadingIndicator = false

        // Fast path when swiping while paused: update metadata instantly without allocating AVPlayer.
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
            restoredPosition = elapsed
            intent = .paused
            phase = .paused
            loadArtwork(for: track, generation: itemGeneration)
            persistPlayback()
            persistQueueSnapshot()
            scheduleNowPlayingUpdate()
            refreshLookahead()
            return
        }

        let hasReadyStandby = allowStandbyPromotion
            && seekPosition == nil
            && standbyDeck?.track.id == track.id
            && standbyDeck?.player.currentItem != nil
            && standbyDeck?.player.currentItem?.status != .failed

        // During rapid swipes without a pre-warmed standby deck, update UI immediately
        // and defer AVPlayer/AudioStream startup until swiping settles (160 ms).
        if isRapidBurst && !hasReadyStandby && seekPosition == nil {
            stopOutgoingFade(restoreActiveVolume: false)
            activeDeck?.teardown()
            activeDeck = nil
            standbyDeck?.teardown()
            standbyDeck = nil
            duration = Self.validDuration(track.duration) ?? 0
            restoredPosition = 0
            intent = .play
            phase = .loading
            let generation = itemGeneration
            loadArtwork(for: track, generation: generation)
            persistPlayback()
            persistQueueSnapshot()
            scheduleNowPlayingUpdate()
            deferredStartTask = Task { @MainActor [weak self] in
                do { try await Task.sleep(nanoseconds: 160_000_000) } catch { return }
                guard let self, !Task.isCancelled, self.itemGeneration == generation,
                      self.serverURL == server, self.wantsPlayback, self.audioEndpoint != nil else { return }
                self.deferredStartTask = nil
                self.resume(.automatic)
            }
            return
        }

        // Micro-fade out the previous track over 65 ms so manual skips never click.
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

        nextDeck.player.volume = sleepTimer.volumeGain
        activeDeck = nextDeck
        attachActiveObservers(to: nextDeck, generation: itemGeneration, server: server)

        let itemDur = nextDeck.player.currentItem.flatMap { Self.validDuration($0.duration.seconds) }
        duration = itemDur ?? Self.validDuration(track.duration) ?? 0
        restoredPosition = nil
        if let seekPosition, seekPosition > 0 {
            seek(seekPosition)
        }
        loadArtwork(for: track, generation: itemGeneration)
        persistPlayback()
        persistQueueSnapshot()
        resume(.manual)
        refreshLookahead()
    }

    enum ResumeReason { case manual, automatic, rebuild, direct }

    func resume(_ reason: ResumeReason) {
        deferredStartTask?.cancel()
        deferredStartTask = nil
        if sleepTimer.reconcile(now: Date(), applyVolume: false), reason != .manual { return }
        guard let track = current, let endpoint = audioEndpoint, let server = serverURL else { return }

        // Category survives suspension, session activation does not. A manual Play
        // must work even when iOS never delivered the matching interruption end.
        do {
            let session = AVAudioSession.sharedInstance()
            if session.category != .playback && session.category != .playAndRecord {
                try session.setCategory(.playback, mode: .default)
            }
            try session.setActive(true)
        } catch {
            pause(keepFailedPhase: true)
            errorMessage = "Не удалось начать воспроизведение: \(error.localizedDescription)"
            phase = .failed
            updateNowPlaying()
            return
        }

        let recovering = reason == .rebuild || reason == .direct
        if !recovering { recovery = PlaybackRecovery() }
        intent = .play
        errorMessage = nil
        if reachedEnd {
            reachedEnd = false
            seek(0)
        }

        if let deck = activeDeck, deck.player.currentItem == nil || deck.player.status == .failed
            || deck.player.currentItem?.status == .failed {
            discardActiveDeck()
        }
        if activeDeck == nil {
            let position = restoredPosition ?? elapsed
            let deck: PlaybackDeck
            if position == 0, !recovering,
               let standby = standbyDeck, standby.track.id == track.id,
               standby.player.currentItem != nil, standby.player.currentItem?.status != .failed {
                standbyDeck = nil
                standby.standbyStatusObserver?.invalidate()
                standby.standbyStatusObserver = nil
                deck = standby
            } else {
                deck = buildDeck(for: track, endpoint: endpoint, direct: reason == .direct)
            }
            restoredPosition = nil
            activeDeck = deck
            attachActiveObservers(to: deck, generation: itemGeneration, server: server)
            if position > 0 { seek(position) }
            refreshLookahead()
        }
        guard let deck = activeDeck else { return }
        if fadeTimer == nil { deck.player.volume = sleepTimer.volumeGain }
        if pendingSeek != .waitingForItem { deck.player.play() }
        phase = deck.player.timeControlStatus == .playing ? .playing : .loading
        monitorPlayback(on: deck)
        scheduleFadeBoundary(for: deck)
        updateNowPlaying()
    }

    /// Keep the queue entry, artwork generation and last requested position.
    /// Old observers are scoped to the deck and cannot mutate its replacement.
    func discardActiveDeck() {
        stopOutgoingFade(restoreActiveVolume: false)
        pendingSeek = nil
        restoredPosition = current == nil ? nil : elapsed
        activeDeck?.teardown()
        activeDeck = nil
    }

    func pause(keepFailedPhase: Bool = false) {
        intent = .paused
        pauseTransport(keepFailedPhase: keepFailedPhase)
    }

    func pauseTransport(keepFailedPhase: Bool = false) {
        deferredStartTask?.cancel()
        deferredStartTask = nil
        stopOutgoingFade(restoreActiveVolume: false)
        if let deck = activeDeck {
            if deck.player.currentItem?.status != .readyToPlay || pendingSeek != nil {
                discardActiveDeck()
            } else {
                deck.recoveryTask?.cancel()
                deck.recoveryTask = nil
                deck.player.pause()
                deck.player.volume = 1.0
                if !reachedEnd { elapsed = max(elapsed, displayPosition) }
            }
        }
        if !keepFailedPhase { phase = current == nil ? .idle : .paused }
        persistPlayback()
        updateNowPlaying()
    }

    func advance(automatically: Bool, autoplay: Bool = true) {
        guard queueState.current != nil else { return }
        let outcome = queueState.advance(automatically: automatically, sleepTimer: sleepTimerOption)
        switch outcome {
        case .pauseForSleepTimer:
            sleepTimer.clear(restoreVolume: false)
            stopOutgoingFade(restoreActiveVolume: false)
            reachedEnd = true
            if duration > 0 { elapsed = duration }
            pause()
            activeDeck?.player.volume = 1.0
            updateNowPlaying()
        case .repeatCurrent(let entry):
            if standbyDeck?.track.id == entry.item.id, standbyDeck?.player.currentItem != nil {
                startCurrentEntry(allowStandbyPromotion: true, autoplay: autoplay)
            } else {
                stopOutgoingFade(restoreActiveVolume: true)
                reachedEnd = false
                elapsed = 0
                activeDeck?.player.seek(to: .zero)
                if autoplay { resume(.automatic) }
                refreshLookahead()
            }
        case .advance:
            syncQueueOutputs()
            startCurrentEntry(allowStandbyPromotion: true, autoplay: autoplay)
        case .stop:
            if automatically {
                stopOutgoingFade(restoreActiveVolume: true)
                reachedEnd = true
                if duration > 0 { elapsed = duration }
                pause()
                updateNowPlaying()
            }
        }
    }

    func scheduleFadeBoundary(for deck: PlaybackDeck) {
        deck.clearFadeBoundary()
        guard activeDeck === deck else { return }
        switch queueState.automaticAction(sleepTimer: sleepTimerOption) {
        case .stop, .pauseForSleepTimer:
            return
        case .repeatCurrent, .advance:
            break
        }
        let overlap = CrossfadeMath.effectiveDuration(configured: crossfadeSeconds, trackDuration: duration)
        guard overlap > 0 else { return }
        let start = duration - overlap
        let generation = itemGeneration
        let time = CMTime(seconds: start, preferredTimescale: 60_000)
        deck.fadeBoundary = deck.player.addBoundaryTimeObserver(forTimes: [NSValue(time: time)], queue: .main) {
            [weak self, weak deck] in
            Task { @MainActor [weak self, weak deck] in
                guard let self, let deck, self.activeDeck === deck, self.itemGeneration == generation else { return }
                let position = deck.player.currentTime().seconds
                guard position.isFinite, position >= start - 0.001 else { return }
                self.beginCrossfadeIfReady(at: max(start, position))
            }
        }
    }

    func beginCrossfadeIfReady(at position: Double) {
        guard wantsPlayback, isPlaying, outgoingDeck == nil, !fadeIsCrossfade, fadeTimer == nil, pendingSeek == nil,
              let outgoing = activeDeck, let endpoint = audioEndpoint, let server = serverURL else { return }

        guard CrossfadeMath.shouldBeginCrossfade(position: position, duration: duration, configured: crossfadeSeconds) else {
            return
        }

        switch queueState.automaticAction(sleepTimer: sleepTimerOption) {
        case .stop, .pauseForSleepTimer:
            return
        case .repeatCurrent(let entry):
            if standbyDeck == nil && !isOffline(entry.item) { return }
        case .advance:
            break
        }

        let committed = queueState.advance(automatically: true, sleepTimer: sleepTimerOption)
        let nextEntry: QueueEntry<Track>
        switch committed {
        case .repeatCurrent(let entry), .advance(let entry):
            nextEntry = entry
        case .stop, .pauseForSleepTimer:
            return
        }
        let nextTrack = nextEntry.item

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
        itemGeneration = UUID()
        attachActiveObservers(to: incoming, generation: itemGeneration, server: server)

        syncQueueOutputs()
        elapsed = 0
        let incomingDur = incoming.player.currentItem.flatMap { Self.validDuration($0.duration.seconds) }
        duration = incomingDur ?? Self.validDuration(nextTrack.duration) ?? 0
        reachedEnd = false
        pendingSeek = nil
        loadArtwork(for: nextTrack, generation: itemGeneration)
        persistPlayback()
        persistQueueSnapshot()

        beginFade(outgoing: outgoing, duration: remaining, isCrossfade: true)
        recovery = PlaybackRecovery()
        incoming.player.play()
        phase = incoming.player.timeControlStatus == .playing ? .playing : .loading
        monitorPlayback(on: incoming)
        scheduleFadeBoundary(for: incoming)
        updateNowPlaying()
        refreshLookahead()
    }

    func beginFade(outgoing: PlaybackDeck, duration: Double, isCrossfade: Bool) {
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

    private func stepFade() {
        let now = ProcessInfo.processInfo.systemUptime
        let progress = min(1.0, max(0.0, (now - fadeStartedAt) / fadeDuration))
        let sleepGain = sleepTimer.volumeGain

        if fadeIsCrossfade {
            let gains = fadeCurves.gains(progress: progress)
            outgoingDeck?.player.volume = outgoingStartVolume * gains.outgoing * sleepGain
            activeDeck?.player.volume = gains.incoming * sleepGain
        } else {
            outgoingDeck?.player.volume = outgoingStartVolume * Float(1.0 - progress) * sleepGain
        }

        if progress >= 1.0 {
            stopOutgoingFade(restoreActiveVolume: true)
        }
    }

    func stopOutgoingFade(restoreActiveVolume: Bool) {
        fadeTimer?.cancel()
        fadeTimer = nil
        outgoingDeck?.teardown()
        outgoingDeck = nil
        fadeIsCrossfade = false
        if restoreActiveVolume {
            activeDeck?.player.volume = sleepTimer.volumeGain
        }
    }

    // MARK: - Deck Construction & Observers

    func buildDeck(
        for track: Track,
        endpoint: URL,
        direct: Bool,
        startWarmingStream: Bool = false
    ) -> PlaybackDeck {
        let source = OfflineAudioStore.audioURL(track.id, endpoint: endpoint)
        let asset: AVURLAsset
        var deckStream: AudioStream?

        if !direct, let local = offline.offlineAudioURL(for: track.id) {
            asset = AVURLAsset(url: local)
            offline.touchAutomaticUse(trackID: track.id, audioURL: local)
        } else if !direct, let existingPreload = preloadStreams[track.id] {
            deckStream = existingPreload
            asset = existingPreload.makeAsset()
            if startWarmingStream { existingPreload.warm() }
        } else if !direct, let server = serverURL,
                  !offline.isDownloading(id: track.id),
                  offline.pinnedStreams[track.id] == nil,
                  !preloadFailedIDs.contains(track.id) {
            let loader = makeAudioStream(for: track, endpoint: endpoint, server: server, isPreload: startWarmingStream)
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
        if equalizerNeedsTap { updateEqualizerTap(on: deck) }
        return deck
    }

    func updateEqualizerTap(on deck: PlaybackDeck) {
        deck.mixTask?.cancel()
        deck.mixTask = nil
        guard let item = deck.player.currentItem else { return }
        guard equalizerNeedsTap else {
            item.audioMix = nil
            return
        }
        // A live deck already has player item tracks. A new deck may still be loading.
        if let audio = item.tracks.first(where: { $0.assetTrack?.mediaType == .audio })?.assetTrack {
            item.audioMix = LCMakeAudioMix(audio, deck.meter)
            return
        }
        let asset = item.asset
        deck.mixTask = Task { @MainActor [weak self, weak deck, weak item] in
            guard let audio = try? await asset.loadTracks(withMediaType: .audio).first,
                  !Task.isCancelled, self?.equalizerNeedsTap == true,
                  let deck, let item, deck.player.currentItem === item else { return }
            item.audioMix = LCMakeAudioMix(audio, deck.meter)
        }
    }

    func attachActiveObservers(to deck: PlaybackDeck, generation: UUID, server: URL) {
        deck.detachActiveObservers()

        deck.timeObserver = deck.player.addPeriodicTimeObserver(
            forInterval: CMTime(seconds: 0.25, preferredTimescale: 600), queue: .main
        ) { [weak self, weak deck] _ in
            Task { @MainActor [weak self, weak deck] in
                guard let self, let deck, self.activeDeck === deck,
                      self.itemGeneration == generation, self.serverURL == server,
                      self.wantsPlayback, deck.player.currentItem != nil, self.pendingSeek == nil else { return }
                let value = deck.player.currentTime().seconds
                guard value.isFinite else { return }
                let position = max(0, value)
                self.elapsed = position
                if self.wantsPlayback, deck.player.timeControlStatus == .playing {
                    self.recovery.recordProgress(position)
                }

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

        deck.timeControlObserver = deck.player.observe(\.timeControlStatus, options: [.initial, .new]) { [weak self, weak deck] _, _ in
            Task { @MainActor [weak self, weak deck] in
                guard let self, let deck, self.activeDeck === deck,
                      self.itemGeneration == generation, self.serverURL == server else { return }
                let status = deck.player.timeControlStatus
                if !self.wantsPlayback {
                    if status != .paused { deck.player.pause() }
                    if self.phase != .failed && self.current != nil { self.phase = .paused }
                    return
                }
                let nextPhase: PlaybackPhase
                switch status {
                case .playing: nextPhase = .playing
                case .waitingToPlayAtSpecifiedRate: nextPhase = .loading
                case .paused: nextPhase = self.reachedEnd ? .paused : .loading
                @unknown default: nextPhase = .loading
                }
                self.monitorPlayback(on: deck)
                if self.phase != nextPhase {
                    self.phase = nextPhase
                    self.updateNowPlaying()
                }
            }
        }

        if let item = deck.player.currentItem {
            deck.statusObserver = item.observe(\.status, options: [.initial, .new]) { [weak self, weak deck, weak item] _, _ in
                Task { @MainActor [weak self, weak deck, weak item] in
                    guard let self, let deck, let item,
                          self.activeDeck === deck, deck.player.currentItem === item,
                          self.itemGeneration == generation, self.serverURL == server else { return }
                    if item.status == .failed {
                        self.playbackFailed(item.error?.localizedDescription, deck: deck, generation: generation, server: server)
                    } else if item.status == .readyToPlay, self.pendingSeek == .waitingForItem {
                        self.seek(self.elapsed)
                        if self.wantsPlayback { deck.player.play() }
                    }
                }
            }
            deck.durationObserver = item.observe(\.duration, options: [.initial, .new]) { [weak self, weak deck, weak item] _, _ in
                Task { @MainActor [weak self, weak deck, weak item] in
                    guard let self, let deck, let item,
                          self.activeDeck === deck, deck.player.currentItem === item,
                          self.itemGeneration == generation, self.serverURL == server else { return }
                    if let value = Self.validDuration(item.duration.seconds), self.duration != value {
                        self.duration = value
                        self.updateNowPlaying()
                    }
                    self.scheduleFadeBoundary(for: deck)
                }
            }
        }
    }

    // A player can stop without reporting an item error. Only watch while
    // starting, seeking or stalled, never poll during normal playback.
    func monitorPlayback(on deck: PlaybackDeck, stalled: Bool = false) {
        deck.recoveryTask?.cancel()
        deck.recoveryTask = nil
        let status = deck.player.timeControlStatus
        guard stalled || status != .playing || pendingSeek != nil else { return }
        let readyButPaused = status == .paused && deck.player.currentItem?.status == .readyToPlay && pendingSeek == nil
        guard let delay = PlaybackRecovery.timeout(intent: intent, reachedEnd: reachedEnd, readyButPaused: readyButPaused) else { return }

        let position = displayPosition
        deck.recoveryTask = Task { @MainActor [weak self, weak deck] in
            do { try await Task.sleep(nanoseconds: UInt64(delay * 1_000_000_000)) } catch { return }
            guard !Task.isCancelled, let self, let deck, self.activeDeck === deck,
                  self.wantsPlayback, !self.reachedEnd else { return }
            deck.recoveryTask = nil
            guard !self.sleepTimer.reconcile(now: Date(), applyVolume: false) else { return }
            if self.pendingSeek == nil && (self.displayPosition > position + 0.1
                || (deck.player.timeControlStatus == .playing && !stalled)) {
                if deck.player.timeControlStatus != .playing { self.monitorPlayback(on: deck) }
                return
            }
            self.recoverPlayback(on: deck)
        }
    }

    func playbackFailed(_ message: String?, deck: PlaybackDeck, generation: UUID, server: URL) {
        guard activeDeck === deck, itemGeneration == generation, serverURL == server else { return }
        recoverPlayback(on: deck, failed: true, message: message)
    }

    func recoverPlayback(on deck: PlaybackDeck, failed: Bool = false, message: String? = nil) {
        guard activeDeck === deck else { return }
        let local = (deck.player.currentItem?.asset as? AVURLAsset)?.url.isFileURL == true
        if failed, wantsPlayback, local, isAutomatic(deck.track) { removeOffline(deck.track) }
        let action = recovery.nextAction(
            intent: intent, position: elapsed, failed: failed, isDirect: deck.isDirect,
            localAvailable: local || isOffline(deck.track)
        )
        discardActiveDeck()
        switch action {
        case .waitForPlay:
            return
        case .rebuild, .direct:
            resume(action == .direct ? .direct : .rebuild)
        case .fail:
            pause(keepFailedPhase: true)
            errorMessage = "Ошибка воспроизведения: \(message ?? "не удалось продолжить трек. Нажмите для повтора.")"
            phase = .failed
            updateNowPlaying()
        }
    }
}
