import Foundation

enum PlaybackRepeatMode: String, CaseIterable, Codable {
    case off, all, one
}

enum PlaybackSettings {
    static let crossfadeKey = "lostcloud.playback.crossfade"
    static let preloadKey = "lostcloud.playback.preload"
    static let defaultCrossfade: Double = 4.0
    static let maxCrossfade: Double = 12.0
    static let preloadCount: Int = 3

    static func clampCrossfade(_ seconds: Double) -> Double {
        guard seconds.isFinite else { return 0 }
        return min(maxCrossfade, max(0, seconds.rounded()))
    }
}

enum CrossfadeMath {
    /// Clamps crossfade so short tracks or intros are never swallowed by an oversized overlap.
    static func effectiveDuration(configured: Double, trackDuration: Double) -> Double {
        let clamped = PlaybackSettings.clampCrossfade(configured)
        guard clamped > 0, trackDuration.isFinite, trackDuration >= 5.0 else { return 0 }
        return min(clamped, max(0, (trackDuration - 2.0) * 0.45))
    }

    static func shouldBeginCrossfade(position: Double, duration: Double, configured: Double) -> Bool {
        guard position.isFinite, position >= 0.5 else { return false }
        let effective = effectiveDuration(configured: configured, trackDuration: duration)
        guard effective > 0 else { return false }
        return (duration - position) <= effective
    }

    /// Equal-power sine/cosine law keeps perceived loudness constant (out^2 + in^2 == 1)
    /// without the 3 dB mid-transition volume dip of a linear fade.
    static func equalPowerGains(progress: Double) -> (outgoing: Float, incoming: Float) {
        let t = min(1.0, max(0.0, progress.isFinite ? progress : 1.0))
        let angle = t * (.pi * 0.5)
        return (Float(cos(angle)), Float(sin(angle)))
    }
}

enum QueuePlanner {
    /// Ensures `remaining` (which pops from the end via `popLast()`) always holds at least
    /// `minimum` future items when `repeatMode == .all` is active in shuffle mode.
    static func ensureShuffleLookahead(
        currentIndex: Int,
        queueCount: Int,
        repeatMode: PlaybackRepeatMode,
        history: [Int],
        position: Int,
        remaining: inout [Int],
        minimum: Int = PlaybackSettings.preloadCount
    ) {
        guard repeatMode == .all, queueCount > 0 else { return }
        let historyAhead = max(0, history.count - 1 - position)
        while historyAhead + remaining.count < minimum {
            let lastScheduled: Int = {
                if let earliestInRemaining = remaining.first {
                    return earliestInRemaining
                }
                if let lastHistory = history.last {
                    return lastHistory
                }
                return currentIndex
            }()
            var cycle = Array(0..<queueCount).shuffled()
            // In `remaining`, items are consumed from the end (`popLast()`), so `cycle.last`
            // will be played right after the existing `remaining` items finish. Avoid immediate
            // back-to-back repetition across cycle boundaries when the queue has 2+ tracks.
            if queueCount > 1, cycle.last == lastScheduled, let swapIdx = cycle.firstIndex(where: { $0 != lastScheduled }) {
                cycle.swapAt(swapIdx, cycle.count - 1)
            }
            remaining.insert(contentsOf: cycle, at: 0)
        }
    }

    /// Returns the next queue index that should play on transition.
    /// - When `automatically == true` and `repeatMode == .one`, returns `currentIndex`.
    /// - Does not mutate shuffle state; use `stepForward` to commit the move.
    static func peekNextIndex(
        currentIndex: Int,
        queueCount: Int,
        shuffle: Bool,
        repeatMode: PlaybackRepeatMode,
        automatically: Bool,
        history: [Int],
        position: Int,
        remaining: [Int]
    ) -> Int? {
        guard queueCount > 0, (0..<queueCount).contains(currentIndex) else { return nil }
        if automatically && repeatMode == .one {
            return currentIndex
        }
        if shuffle {
            if position + 1 < history.count {
                let candidate = history[position + 1]
                return (0..<queueCount).contains(candidate) ? candidate : nil
            }
            if let candidate = remaining.last, (0..<queueCount).contains(candidate) {
                return candidate
            }
            if repeatMode == .all {
                return queueCount == 1 ? 0 : (0..<queueCount).first { $0 != currentIndex }
            }
            return nil
        } else {
            if currentIndex + 1 < queueCount {
                return currentIndex + 1
            }
            return repeatMode == .all ? 0 : nil
        }
    }

    /// Returns up to `limit` ordered upcoming queue indices for preloading.
    /// Excludes duplicates so we never schedule two preloads for the same track.
    static func upcomingIndices(
        currentIndex: Int,
        queueCount: Int,
        shuffle: Bool,
        repeatMode: PlaybackRepeatMode,
        history: [Int],
        position: Int,
        remaining: [Int],
        limit: Int = PlaybackSettings.preloadCount
    ) -> [Int] {
        guard limit > 0, queueCount > 0, (0..<queueCount).contains(currentIndex) else { return [] }
        var result: [Int] = []

        func appendUnique(_ idx: Int) {
            guard (0..<queueCount).contains(idx), idx != currentIndex, !result.contains(idx) else { return }
            result.append(idx)
        }

        if shuffle {
            if position + 1 < history.count {
                for idx in history[(position + 1)...] {
                    appendUnique(idx)
                    if result.count >= limit { return result }
                }
            }
            for idx in remaining.reversed() {
                appendUnique(idx)
                if result.count >= limit { return result }
            }
        } else {
            var cursor = currentIndex + 1
            var steps = 0
            let maxSteps = repeatMode == .all ? queueCount : (queueCount - cursor)
            while steps < maxSteps && result.count < limit {
                let idx = cursor % queueCount
                appendUnique(idx)
                cursor += 1
                steps += 1
            }
        }
        return result
    }
}

struct QueueSessionSnapshot<Item: Codable>: Codable {
    let server: String
    let queue: [Item]
    let queueIndex: Int
    let shuffle: Bool
    let repeatMode: PlaybackRepeatMode
    let shuffleHistory: [Int]
    let shufflePosition: Int
    let shuffleRemaining: [Int]

    /// Validates and repairs indices so a restored snapshot can never crash on out-of-range access.
    func sanitized() -> QueueSessionSnapshot<Item>? {
        guard !queue.isEmpty else { return nil }
        let validIndex = queue.indices.contains(queueIndex) ? queueIndex : 0
        var history = shuffleHistory.filter { queue.indices.contains($0) }
        var position = shufflePosition
        var remaining = shuffleRemaining.filter { queue.indices.contains($0) }

        if shuffle {
            if history.isEmpty || !history.indices.contains(position) || history[position] != validIndex {
                history = [validIndex]
                position = 0
                remaining = queue.indices.filter { $0 != validIndex }.shuffled()
            }
            QueuePlanner.ensureShuffleLookahead(
                currentIndex: validIndex,
                queueCount: queue.count,
                repeatMode: repeatMode,
                history: history,
                position: position,
                remaining: &remaining
            )
        } else {
            history = []
            position = 0
            remaining = []
        }

        return QueueSessionSnapshot(
            server: server,
            queue: queue,
            queueIndex: validIndex,
            shuffle: shuffle,
            repeatMode: repeatMode,
            shuffleHistory: history,
            shufflePosition: position,
            shuffleRemaining: remaining
        )
    }
}
