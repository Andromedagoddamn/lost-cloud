import Foundation

enum PlaybackRepeatMode: String, CaseIterable, Codable {
    case off, all, one
}

enum PlaybackSettings {
    static let crossfadeKey = "lostcloud.playback.crossfade"
    static let lastCrossfadeKey = "lostcloud.eq.lastCrossfade"
    static let preloadKey = "lostcloud.playback.preload"
    static let defaultCrossfade: Double = 4.0
    static let crossfadeStep = 0.01
    static let maxCrossfade: Double = 12.0
    static let preloadCount: Int = 3

    static func clampCrossfade(_ seconds: Double) -> Double {
        guard seconds.isFinite else { return 0 }
        return (min(maxCrossfade, max(0, seconds)) * 100).rounded() / 100
    }

    static func crossfadeNumber(_ seconds: Double) -> String {
        let amount = Int((clampCrossfade(seconds) * 100).rounded())
        return String(format: "%d,%02d", amount / 100, amount % 100)
    }

    static func crossfadeLabel(_ seconds: Double) -> String {
        crossfadeNumber(seconds) + " с"
    }

    // The decimal pad follows the keyboard language. Accept either separator
    // and reject out-of-range values instead of silently changing the input.
    static func parseCrossfade(_ text: String) -> Double? {
        let raw = text.trimmingCharacters(in: .whitespacesAndNewlines)
            .replacingOccurrences(of: ",", with: ".")
        let parts = raw.split(separator: ".", omittingEmptySubsequences: false)
        guard parts.count <= 2, parts.last?.isEmpty == false,
              parts.count == 1 || parts[1].count <= 2,
              parts.allSatisfy({ $0.utf8.allSatisfy { (48...57).contains($0) } }),
              let seconds = Double(raw), (crossfadeStep...maxCrossfade).contains(seconds)
        else { return nil }
        return clampCrossfade(seconds)
    }

    static func restoredCrossfade(_ last: Double) -> Double {
        let value = clampCrossfade(last)
        return value > 0 ? value : defaultCrossfade
    }
}

enum CrossfadeMath {
    // A one-sided drag moves both edges. A pinch already measures the full span.
    static func stretchedDuration(_ seconds: Double, outward: Double, width: Double, pinch: Bool) -> Double {
        guard width > 0 else { return seconds }
        let delta = outward / (width * 0.46) * (pinch ? 1 : 2) * PlaybackSettings.maxCrossfade
        return min(PlaybackSettings.maxCrossfade, max(PlaybackSettings.crossfadeStep, seconds + delta))
    }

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
        return position >= duration - effective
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
        guard queueCount > 0 else { return }
        guard repeatMode == .all else {
            // Lookahead prepends complete shuffled cycles. The unfinished
            // cycle is consumed from the tail and must keep its exact order.
            let extra = remaining.count - remaining.count % queueCount
            if extra > 0 { remaining.removeFirst(extra) }
            return
        }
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
    func sanitized(preferredIndex: Int? = nil) -> QueueSessionSnapshot<Item>? {
        guard !queue.isEmpty else { return nil }
        let requestedIndex = preferredIndex ?? queueIndex
        let validIndex = queue.indices.contains(requestedIndex) ? requestedIndex : 0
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

struct FadeShape: Codable, Equatable {
    var position = 0.5
    var power = 1.0

    func gain(_ t: Double, incoming: Bool) -> Double {
        let phase = incoming ? t : 1 - t
        if phase <= 0 { return 0 }
        if phase >= 1 { return 1 }
        return pow(sin(phase * .pi / 2), power)
    }

    mutating func bend(dx: Double, dy: Double, incoming: Bool) {
        let level = min(0.969, max(0.045, gain(position, incoming: incoming) - dy))
        position = min(0.86, max(0.14, position + dx))
        let base = FadeShape().gain(position, incoming: incoming)
        power = log(level) / log(base)
    }
}

struct FadeCurves: Codable, Equatable {
    static let key = "lostcloud.playback.fadeCurves"
    var outgoing = FadeShape()
    var incoming = FadeShape()

    static func load() -> Self {
        guard let data = UserDefaults.standard.data(forKey: key),
              let pair = try? JSONDecoder().decode(Self.self, from: data),
              [pair.outgoing, pair.incoming].allSatisfy({ (0.14...0.86).contains($0.position) && $0.power > 0 })
        else { return Self() }
        return pair
    }

    func gains(progress: Double) -> (outgoing: Float, incoming: Float) {
        (Float(outgoing.gain(progress, incoming: false)), Float(incoming.gain(progress, incoming: true)))
    }
}

// Use displacement from the initial touch so returning to that point releases
// the previous direction. A smooth weight keeps the change of direction continuous.
struct PlayerDragMetrics {
    enum Outcome: Equatable { case restore, toggle, page(forward: Bool) }

    let expanded: Bool
    let allowsPaging: Bool
    let pageWidth: CGFloat
    let verticalDistance: CGFloat

    func motion(for translation: CGSize) -> CGSize {
        let horizontal = allowsPaging ? translation.width : 0
        let vertical = expanded ? max(0, translation.height) : min(0, translation.height)
        let total = abs(horizontal) + abs(vertical)
        guard total > 0 else { return .zero }
        let fraction = abs(horizontal) / total
        let weight = fraction * fraction * (3 - 2 * fraction)
        return CGSize(width: horizontal * (0.55 + 0.45 * weight),
                      height: vertical * (1 - 0.45 * weight))
    }

    func outcome(translation: CGSize, predicted: CGSize) -> Outcome {
        let actual = motion(for: translation)
        let projected = motion(for: predicted)
        let horizontal = intent(actual.width, projected.width, threshold: min(80, max(42, pageWidth * 0.18)))
        let vertical = intent(actual.height, projected.height, threshold: min(95, max(52, verticalDistance * 0.18)))
        if horizontal >= 1, horizontal > vertical { return .page(forward: actual.width < 0) }
        return vertical >= 1 ? .toggle : .restore
    }

    private func intent(_ actual: CGFloat, _ projected: CGFloat, threshold: CGFloat) -> CGFloat {
        guard abs(actual) >= 12 else { return 0 }
        let projection = actual.sign == projected.sign ? abs(projected) : 0
        let boost = min(threshold * 0.65, max(0, projection - abs(actual)))
        return (abs(actual) + boost) / threshold
    }
}
