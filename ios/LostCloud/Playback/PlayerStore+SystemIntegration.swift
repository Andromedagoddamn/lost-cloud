import AVFoundation
import Combine
import Foundation
import MediaPlayer
import UIKit

extension PlayerStore {
    // MARK: - Notifications & Audio Session Interruptions

    func installNotifications() {
        let center = NotificationCenter.default

        notifications.append(center.addObserver(forName: .AVPlayerItemDidPlayToEndTime, object: nil, queue: .main) { [weak self] note in
            let item = note.object as? AVPlayerItem
            Task { @MainActor [weak self] in
                guard let self, let item else { return }
                if self.activeDeck?.player.currentItem === item {
                    guard self.wantsPlayback else { return }
                    self.advance(automatically: true)
                } else if self.outgoingDeck?.player.currentItem === item {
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
                if let deck = self.activeDeck, deck.player.currentItem === item, let server = self.serverURL {
                    self.playbackFailed(message ?? item.error?.localizedDescription, deck: deck, generation: self.itemGeneration, server: server)
                } else if self.outgoingDeck?.player.currentItem === item {
                    self.stopOutgoingFade(restoreActiveVolume: true)
                }
            }
        })

        notifications.append(center.addObserver(forName: AVPlayerItem.playbackStalledNotification, object: nil, queue: .main) { [weak self] note in
            let item = note.object as? AVPlayerItem
            Task { @MainActor [weak self] in
                guard let self, let item, let deck = self.activeDeck, deck.player.currentItem === item else { return }
                self.monitorPlayback(on: deck, stalled: true)
            }
        })

        notifications.append(center.addObserver(forName: AVAudioSession.interruptionNotification, object: nil, queue: .main) { [weak self] note in
            let rawType = note.userInfo?[AVAudioSessionInterruptionTypeKey] as? UInt
            let rawOptions = note.userInfo?[AVAudioSessionInterruptionOptionKey] as? UInt ?? 0
            let reason = note.userInfo?[AVAudioSessionInterruptionReasonKey] as? UInt
            let suspended = reason == AVAudioSession.InterruptionReason.appWasSuspended.rawValue
            // The observer runs on .main. Process the event before a subsequent
            // user command can overtake it when the application wakes up.
            MainActor.assumeIsolated {
                self?.handleInterruption(rawType, options: rawOptions, wasSuspended: suspended)
            }
        })

        notifications.append(center.addObserver(forName: AVAudioSession.routeChangeNotification, object: nil, queue: .main) { [weak self] note in
            let rawReason = note.userInfo?[AVAudioSessionRouteChangeReasonKey] as? UInt
            Task { @MainActor [weak self] in
                if rawReason == AVAudioSession.RouteChangeReason.oldDeviceUnavailable.rawValue { self?.pause() }
            }
        })

        notifications.append(center.addObserver(forName: AVAudioSession.mediaServicesWereResetNotification, object: nil, queue: .main) { [weak self] _ in
            Task { @MainActor [weak self] in self?.handleMediaServicesReset() }
        })

        notifications.append(center.addObserver(forName: UIApplication.willEnterForegroundNotification, object: nil, queue: .main) { [weak self] _ in
            Task { @MainActor [weak self] in
                self?.preloadFailedIDs.removeAll()
                _ = self?.sleepTimer.reconcile(now: Date(), applyVolume: true)
            }
        })

        notifications.append(center.addObserver(forName: UIApplication.didBecomeActiveNotification, object: nil, queue: .main) { [weak self] _ in
            Task { @MainActor [weak self] in _ = self?.sleepTimer.reconcile(now: Date(), applyVolume: true) }
        })

        notifications.append(center.addObserver(forName: UIApplication.willResignActiveNotification, object: nil, queue: .main) { [weak self] _ in
            Task { @MainActor [weak self] in self?.flushPendingSnapshotIfNeeded() }
        })

        notifications.append(center.addObserver(forName: UIApplication.didEnterBackgroundNotification, object: nil, queue: .main) { [weak self] _ in
            Task { @MainActor [weak self] in
                guard let self else { return }
                self.persistPlayback()
                self.flushPendingSnapshotIfNeeded()
                let session = AVAudioSession.sharedInstance()
                if self.intent == .paused, session.category == .playback, UIApplication.shared.applicationState == .background {
                    try? session.setActive(false, options: .notifyOthersOnDeactivation)
                }
            }
        })
    }

    private func handleInterruption(_ rawType: UInt?, options: UInt, wasSuspended: Bool) {
        guard let rawType, let type = AVAudioSession.InterruptionType(rawValue: rawType) else { return }
        switch type {
        case .began:
            guard intent.beginInterruption(wasSuspended: wasSuspended) else { return }
            pauseTransport()
        case .ended:
            let allowed = AVAudioSession.InterruptionOptions(rawValue: options).contains(.shouldResume)
            if intent.endInterruption(shouldResume: allowed) { resume(.automatic) }
        @unknown default:
            break
        }
    }

    private func handleMediaServicesReset() {
        intent = .paused
        deferredStartTask?.cancel()
        deferredStartTask = nil
        discardActiveDeck()
        standbyDeck?.teardown()
        standbyDeck = nil
        preloadTask?.cancel()
        preloadTask = nil
        prunePreloadStreams(keeping: [])
        preloadFailedIDs.removeAll()
        if current != nil {
            phase = .paused
        } else {
            phase = .idle
        }
        applySavedEqualizer()
        updateNowPlaying()
    }

    // MARK: - Library Binding & Lock Screen Save Action

    func bindLibrary(_ store: LibraryStore) {
        library = store
        librarySubscription = store.$tracks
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

    // MARK: - Remote Commands & Now Playing Info

    func installRemoteCommands() {
        let center = MPRemoteCommandCenter.shared()
        func add(_ command: MPRemoteCommand, action: @escaping @MainActor (PlayerStore) -> Void) {
            command.isEnabled = true
            let target = command.addTarget { [weak self] _ in
                guard self != nil else { return .commandFailed }
                Task { @MainActor [weak self] in
                    if let self { action(self) }
                }
                return .success
            }
            remoteTargets.append((command, target))
        }
        add(center.playCommand) { $0.resume(.manual) }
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

    func scheduleNowPlayingUpdate(delay: TimeInterval = 0.14) {
        nowPlayingWorkItem?.cancel()
        let item = DispatchWorkItem { [weak self] in
            self?.updateNowPlaying()
        }
        nowPlayingWorkItem = item
        DispatchQueue.main.asyncAfter(deadline: .now() + delay, execute: item)
    }

    func updateNowPlaying() {
        updateRemoteSaveState()
        guard let track = current else { return }
        let rate = phase == .playing ? (activeDeck?.player.rate ?? 1.0) : 0.0
        var info: [String: Any] = [
            MPMediaItemPropertyTitle: track.title,
            MPMediaItemPropertyArtist: track.artist,
            MPNowPlayingInfoPropertyElapsedPlaybackTime: elapsed,
            MPNowPlayingInfoPropertyPlaybackRate: rate,
            MPNowPlayingInfoPropertyPlaybackQueueCount: queue.count
        ]
        if duration > 0 { info[MPMediaItemPropertyPlaybackDuration] = duration }
        if let index = queueState.currentSourceIndex { info[MPNowPlayingInfoPropertyPlaybackQueueIndex] = index }
        if let artwork { info[MPMediaItemPropertyArtwork] = artwork }
        MPNowPlayingInfoCenter.default().nowPlayingInfo = info
    }

    func loadArtwork(for track: Track, generation: UUID) {
        artworkTask?.cancel()
        artwork = nil
        let urls = artworkURLs(for: track)
        guard urls.local != nil || urls.remote != nil else { return }
        let server = serverURL
        if let cached = ArtworkLoader.cachedImage(local: urls.local, remote: urls.remote, pixels: 512) {
            artwork = MPMediaItemArtwork(boundsSize: cached.size) { _ in cached }
            updateNowPlaying()
            return
        }
        artworkTask = Task { [weak self] in
            guard let image = await ArtworkLoader.image(local: urls.local, remote: urls.remote, pixels: 512),
                  !Task.isCancelled, let self,
                  self.itemGeneration == generation, self.serverURL == server else { return }
            self.artwork = MPMediaItemArtwork(boundsSize: image.size) { _ in image }
            self.updateNowPlaying()
        }
    }
}
