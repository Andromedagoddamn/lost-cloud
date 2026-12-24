import Foundation

private func check(_ condition: @autoclosure () -> Bool, _ message: String) {
    if !condition() {
        fputs("FAIL: \(message)\n", stderr)
        exit(1)
    }
}

private func testCrossfadeMath() {
    // Equal-power conservation: out^2 + in^2 == 1 at every point
    for step in 0...20 {
        let p = Double(step) / 20.0
        let gains = CrossfadeMath.equalPowerGains(progress: p)
        let power = gains.outgoing * gains.outgoing + gains.incoming * gains.incoming
        check(abs(power - 1.0) < 0.001, "Equal power violated at \(p): \(power)")
    }
    let start = CrossfadeMath.equalPowerGains(progress: 0)
    check(abs(start.outgoing - 1.0) < 0.0001 && abs(start.incoming) < 0.0001, "Start gains")
    let mid = CrossfadeMath.equalPowerGains(progress: 0.5)
    check(abs(mid.outgoing - 0.7071) < 0.001 && abs(mid.incoming - 0.7071) < 0.001, "Mid gains (-3 dB each)")
    let end = CrossfadeMath.equalPowerGains(progress: 1)
    check(abs(end.outgoing) < 0.0001 && abs(end.incoming - 1.0) < 0.0001, "End gains")

    // Short tracks (< 5s) fall back to pure gapless (0s)
    check(CrossfadeMath.effectiveDuration(configured: 8, trackDuration: 4.2) == 0, "Tiny track must be gapless")
    // Medium tracks clamp overlap to <= 45% of body
    let clamped = CrossfadeMath.effectiveDuration(configured: 12, trackDuration: 12)
    check(abs(clamped - 4.5) < 0.001, "12s track should clamp 12s crossfade to 4.5s, got \(clamped)")
    // Normal tracks use full configured duration
    check(CrossfadeMath.effectiveDuration(configured: 6, trackDuration: 180) == 6, "Full 6s crossfade")

    // Trigger window
    check(!CrossfadeMath.shouldBeginCrossfade(position: 173.5, duration: 180, configured: 6), "Too early")
    check(CrossfadeMath.shouldBeginCrossfade(position: 174.1, duration: 180, configured: 6), "Should trigger inside 6s window")
    check(!CrossfadeMath.shouldBeginCrossfade(position: 179.5, duration: 180, configured: 0), "0s gapless never crossfades")
}

private func testSequentialQueueLookahead() {
    // Repeat off at mid-queue: next 3 tracks
    let mid = QueuePlanner.upcomingIndices(
        currentIndex: 1, queueCount: 6, shuffle: false, repeatMode: .off,
        history: [], position: 0, remaining: [], limit: 3
    )
    check(mid == [2, 3, 4], "Expected [2, 3, 4], got \(mid)")

    // Repeat off near end: stops at boundary
    let tail = QueuePlanner.upcomingIndices(
        currentIndex: 4, queueCount: 6, shuffle: false, repeatMode: .off,
        history: [], position: 0, remaining: [], limit: 3
    )
    check(tail == [5], "Expected [5], got \(tail)")

    // Repeat all wraps smoothly without duplicating currentIndex
    let wrapped = QueuePlanner.upcomingIndices(
        currentIndex: 4, queueCount: 6, shuffle: false, repeatMode: .all,
        history: [], position: 0, remaining: [], limit: 3
    )
    check(wrapped == [5, 0, 1], "Expected [5, 0, 1], got \(wrapped)")

    // Small 2-track queue with repeat all only yields the 1 unique other track
    let pair = QueuePlanner.upcomingIndices(
        currentIndex: 0, queueCount: 2, shuffle: false, repeatMode: .all,
        history: [], position: 0, remaining: [], limit: 3
    )
    check(pair == [1], "Expected [1], got \(pair)")

    // Repeat-one: automatic peek returns currentIndex, manual peek advances, preload still warms upcoming
    let autoOne = QueuePlanner.peekNextIndex(
        currentIndex: 2, queueCount: 5, shuffle: false, repeatMode: .one,
        automatically: true, history: [], position: 0, remaining: []
    )
    let manualOne = QueuePlanner.peekNextIndex(
        currentIndex: 2, queueCount: 5, shuffle: false, repeatMode: .one,
        automatically: false, history: [], position: 0, remaining: []
    )
    check(autoOne == 2 && manualOne == 3, "Repeat-one auto vs manual mismatch")
}

private func testShuffleLookaheadAndCycleWrap() {
    // Verify shuffle lookahead across repeat-all boundary never repeats back-to-back
    for _ in 0..<40 {
        let history = [2]
        var remaining = [4] // 4 will play next via popLast()
        QueuePlanner.ensureShuffleLookahead(
            currentIndex: 2, queueCount: 5, repeatMode: .all,
            history: history, position: 0, remaining: &remaining, minimum: 3
        )
        check(remaining.count >= 3, "Remaining must hold >= 3 items")
        // Pop order is from the end: remaining.last == 4, then the item before it must NOT be 4
        let popOrder = Array(remaining.reversed())
        check(popOrder[0] == 4, "Existing remaining head preserved")
        check(popOrder[1] != 4, "Cycle wrap must avoid back-to-back duplicate track 4")

        let upcoming = QueuePlanner.upcomingIndices(
            currentIndex: 2, queueCount: 5, shuffle: true, repeatMode: .all,
            history: history, position: 0, remaining: remaining, limit: 3
        )
        check(upcoming.count == 3 && !upcoming.contains(2), "3 unique non-current tracks expected: \(upcoming)")
        check(upcoming[0] == 4, "First preloaded track must match next played track")
    }
}

private func testQueueSessionSnapshotPersistence() {
    struct StubTrack: Codable, Equatable {
        let id: String
        let title: String
    }

    let tracks = (0..<5).map { StubTrack(id: "t\($0)", title: "Track \($0)") }
    let original = QueueSessionSnapshot(
        server: "https://example.test",
        queue: tracks,
        queueIndex: 2,
        shuffle: true,
        repeatMode: .all,
        shuffleHistory: [0, 2, 4],
        shufflePosition: 1,
        shuffleRemaining: [1, 3]
    )

    guard let encoded = try? JSONEncoder().encode(original),
          let decoded = try? JSONDecoder().decode(QueueSessionSnapshot<StubTrack>.self, from: encoded),
          let restored = decoded.sanitized() else {
        check(false, "Expected round-trip queue session snapshot")
        return
    }

    check(restored.queue == tracks, "Full queue should round-trip intact")
    check(restored.queueIndex == 2, "Queue index preserved")
    check(restored.shuffle && restored.repeatMode == .all, "Shuffle and repeat modes preserved")
    check(restored.shuffleHistory == [0, 2, 4] && restored.shufflePosition == 1, "Shuffle history and position preserved")
    check(restored.shuffleRemaining.suffix(2) == [1, 3], "Existing shuffle remaining order preserved")

    // Corrupted out-of-range index should safely repair instead of crashing
    let corrupted = QueueSessionSnapshot(
        server: "https://example.test",
        queue: tracks,
        queueIndex: 99,
        shuffle: true,
        repeatMode: .off,
        shuffleHistory: [99, -1],
        shufflePosition: 5,
        shuffleRemaining: [42]
    )
    guard let repaired = corrupted.sanitized() else {
        check(false, "Corrupted non-empty snapshot should repair safely")
        return
    }
    check(repaired.queueIndex == 0, "Invalid queueIndex clamped to 0")
    check(repaired.shuffleHistory == [0] && repaired.shufflePosition == 0, "Invalid shuffle history rebuilt around index 0")
    check(repaired.shuffleRemaining.count == 4 && !repaired.shuffleRemaining.contains(0), "Remaining rebuilt cleanly")

    // Empty queue returns nil
    let empty = QueueSessionSnapshot<StubTrack>(
        server: "https://example.test",
        queue: [],
        queueIndex: 0,
        shuffle: false,
        repeatMode: .off,
        shuffleHistory: [],
        shufflePosition: 0,
        shuffleRemaining: []
    )
    check(empty.sanitized() == nil, "Empty queue snapshot must be rejected")
}

@main
struct PlaybackPlannerTestsMain {
    static func main() {
        testCrossfadeMath()
        testSequentialQueueLookahead()
        testShuffleLookaheadAndCycleWrap()
        testQueueSessionSnapshotPersistence()
        print("PlaybackPlannerTests OK")
    }
}
