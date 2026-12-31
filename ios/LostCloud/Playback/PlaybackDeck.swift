import AVFoundation
import Foundation

/// Encapsulates a single AVPlayer deck (active, pre-rolled standby, or outgoing crossfade).
final class PlaybackDeck: @unchecked Sendable {
    let id = UUID()
    let player = AVPlayer()
    let meter = LCPlaybackMeter()
    let track: Track
    let isDirect: Bool
    var stream: AudioStream?
    var mixTask: Task<Void, Never>?
    var recoveryTask: Task<Void, Never>?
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
        recoveryTask?.cancel()
        recoveryTask = nil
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
        // Keep `stream` alive until `AVPlayer` finishes detaching the item on the background queue.
        let dyingPlayer = player
        let dyingStream = stream
        stream = nil
        DispatchQueue.global(qos: .utility).async {
            dyingPlayer.replaceCurrentItem(with: nil)
            _ = dyingStream
        }
    }
}
