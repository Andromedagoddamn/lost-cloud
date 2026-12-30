import Combine
import Foundation

/// Isolated sleep-timer controller so 1 Hz countdown ticks never trigger
/// global SwiftUI invalidations across views observing `PlayerStore`.
@MainActor
final class SleepTimerController: ObservableObject {
    @Published private(set) var option: SleepTimerOption = .off
    @Published private(set) var label: String?

    private(set) var volumeGain: Float = 1.0
    private var deadline: Date?
    private var ticker: DispatchSourceTimer?
    private var fastMode = false

    var isActive: Bool { option != .off }

    var onVolumeChange: ((Float) -> Void)?
    var onExpire: (() -> Void)?
    var onOptionChange: (() -> Void)?

    deinit {
        ticker?.cancel()
    }

    func set(_ next: SleepTimerOption, hasCurrentTrack: Bool) {
        switch next {
        case .off:
            clear(restoreVolume: true)
            onOptionChange?()

        case .endOfTrack:
            guard hasCurrentTrack else {
                clear(restoreVolume: true)
                onOptionChange?()
                return
            }
            ticker?.cancel()
            ticker = nil
            fastMode = false
            deadline = nil
            volumeGain = 1.0
            option = .endOfTrack
            label = SleepTimerMath.label(for: .endOfTrack, deadline: nil, now: Date())
            onVolumeChange?(1.0)
            onOptionChange?()

        case .minutes(let minutes):
            guard minutes > 0 else {
                set(.off, hasCurrentTrack: hasCurrentTrack)
                return
            }
            let now = Date()
            let target = now.addingTimeInterval(TimeInterval(minutes * 60))
            deadline = target
            volumeGain = 1.0
            option = .minutes(minutes)
            label = SleepTimerMath.label(for: option, deadline: target, now: now)
            onVolumeChange?(1.0)
            startTicker(fast: false)
            onOptionChange?()
        }
    }

    /// Checks whether a timed sleep timer has expired (used on ticks, foreground return, and resume).
    @discardableResult
    func reconcile(now: Date = Date(), applyVolume: Bool) -> Bool {
        guard case .minutes = option, let deadline else { return false }
        let remaining = SleepTimerMath.remainingSeconds(deadline: deadline, now: now)
        if remaining <= 0 {
            clear(restoreVolume: false)
            onExpire?()
            return true
        }

        let newLabel = SleepTimerMath.label(for: option, deadline: deadline, now: now)
        if label != newLabel {
            label = newLabel
        }

        let gain = SleepTimerMath.volumeMultiplier(remaining: remaining)
        volumeGain = gain
        if applyVolume {
            onVolumeChange?(gain)
        }

        let needsFast = remaining <= SleepTimerMath.fadeOutWindow + 0.5
        if needsFast != fastMode {
            startTicker(fast: needsFast)
        }
        return false
    }

    func clear(restoreVolume: Bool) {
        ticker?.cancel()
        ticker = nil
        fastMode = false
        deadline = nil
        volumeGain = 1.0
        if option != .off { option = .off }
        if label != nil { label = nil }
        if restoreVolume {
            onVolumeChange?(1.0)
        }
    }

    private func startTicker(fast: Bool) {
        ticker?.cancel()
        fastMode = fast
        let timer = DispatchSource.makeTimerSource(queue: .main)
        let intervalMs = fast ? 50 : 250
        timer.schedule(
            deadline: .now() + .milliseconds(intervalMs),
            repeating: .milliseconds(intervalMs),
            leeway: .milliseconds(fast ? 10 : 50)
        )
        timer.setEventHandler { [weak self] in
            self?.reconcile(now: Date(), applyVolume: true)
        }
        ticker = timer
        timer.resume()
    }
}
