import Foundation

private func check(_ condition: @autoclosure () -> Bool, _ message: String) {
    if !condition() {
        fputs("FAIL: \(message)\n", stderr)
        exit(1)
    }
}

private func testCrossfadeMath() {
    var pair = FadeCurves()
    pair.outgoing.bend(dx: -0.1, dy: 0.2, incoming: false)
    check(pair.incoming == FadeShape(), "Independent shapes")
    check(abs(pair.outgoing.gain(0.4, incoming: false) - (sqrt(0.5) - 0.2)) < 0.00001, "Handle follows finger")
    pair.incoming.bend(dx: 2, dy: -2, incoming: true)
    check(pair.gains(progress: 0) == (1, 0) && pair.gains(progress: 1) == (0, 1), "Exact endpoints")
    let data = try! JSONEncoder().encode(pair)
    check((try? JSONDecoder().decode(FadeCurves.self, from: data)) == pair, "Restored curves")
    for i in 1...100 {
        let a = pair.gains(progress: Double(i - 1) / 100)
        let b = pair.gains(progress: Double(i) / 100)
        check(b.incoming >= a.incoming && b.outgoing <= a.outgoing, "Monotone gains")
    }
    let stretch = CrossfadeMath.stretchedDuration
    check(abs(stretch(6, 23, 400, false) - 9) < 0.00001, "One edge stretches outwards")
    check(abs(stretch(6, 46, 400, true) - 9) < 0.00001, "Two edges match the same drag")
    check(abs(stretch(9, -46, 400, true) - 6) < 0.00001, "Pinch contracts")
    check(stretch(3, -300, 300, true) == 0.01, "Pinch never disables playback settings")
    check(stretch(0.01, 300, 300, false) == 12, "Can expand from minimum")
    check(stretch(3, 0, 300, true) == 3, "Stationary fingers preserve duration")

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

    for tick in 1...1200 {
        let value = Double(tick) / 100
        check(PlaybackSettings.clampCrossfade(value) == value, "Must preserve hundredths")
        check(CrossfadeMath.shouldBeginCrossfade(position: 180 - value, duration: 180, configured: value), "Boundary missed")
        check(!CrossfadeMath.shouldBeginCrossfade(position: 180 - value - 0.001, duration: 180, configured: value), "Early boundary")
    }
    check(PlaybackSettings.crossfadeLabel(0.01) == "0,01 с", "Minimum display")
    check(PlaybackSettings.crossfadeLabel(4.099) == "4,10 с", "Rounded display")
    check(PlaybackSettings.clampCrossfade(12.1) == 12, "Upper bound")
    check(PlaybackSettings.clampCrossfade(-1) == 0, "Lower bound")
    // Trigger window
    check(!CrossfadeMath.shouldBeginCrossfade(position: 173.5, duration: 180, configured: 6), "Too early")
    check(CrossfadeMath.shouldBeginCrossfade(position: 174.1, duration: 180, configured: 6), "Should trigger inside 6s window")
    check(!CrossfadeMath.shouldBeginCrossfade(position: 179.5, duration: 180, configured: 0), "0s gapless never crossfades")
}

private func testCrossfadeEntry() {
    for tick in 1...1200 {
        let amount = Double(tick) / 100
        let formatted = PlaybackSettings.crossfadeNumber(amount)
        check(PlaybackSettings.parseCrossfade(formatted) == amount, "Comma decimal must round-trip")
        check(PlaybackSettings.parseCrossfade(formatted.replacingOccurrences(of: ",", with: ".")) == amount,
              "Dot decimal must round-trip")
        check(PlaybackSettings.restoredCrossfade(amount) == amount, "Remember the exact overlap")
    }
    for text in ["0", "0,00", "-1", "12,01", "3,455", "1.2.3", "1e0", "NaN", "inf", "3.", ""] {
        check(PlaybackSettings.parseCrossfade(text) == nil, "Invalid crossfade: \(text)")
    }
    check(PlaybackSettings.parseCrossfade(" 3,75 ") == 3.75, "Ignore whitespace on paste")
    check(PlaybackSettings.parseCrossfade(",5") == 0.5, "Allow omitting the leading zero")
    check(PlaybackSettings.parseCrossfade("12") == 12, "Accept integer input")
    check(PlaybackSettings.restoredCrossfade(.nan) == PlaybackSettings.defaultCrossfade, "Recover invalid duration")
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
    var buffered = [2, 0, 1, 0, 2, 1, 2]
    QueuePlanner.ensureShuffleLookahead(currentIndex: 1, queueCount: 3, repeatMode: .off,
                                       history: [0, 1], position: 1, remaining: &buffered)
    check(buffered == [2], "Turning off repeat removes future cycles, keeps unfinished cycle")
    var single = [0, 0, 0]
    QueuePlanner.ensureShuffleLookahead(currentIndex: 0, queueCount: 1, repeatMode: .off,
                                       history: [0], position: 0, remaining: &single)
    check(single.isEmpty, "A single track stops after disabling repeat")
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

    let advanced = original.sanitized(preferredIndex: 3)
    check(advanced?.queueIndex == 3 && advanced?.shuffleHistory.first == 3, "Latest checkpoint wins over old queue index")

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

private func testPlayerGestures() {
    for expanded in [false, true] {
        let metrics = PlayerDragMetrics(expanded: expanded, allowsPaging: true, pageWidth: 390, verticalDistance: 400)
        func outcome(_ x: CGFloat, _ y: CGFloat) -> PlayerDragMetrics.Outcome {
            let delta = CGSize(width: x, height: y)
            return metrics.outcome(translation: delta, predicted: delta)
        }
        let direction: CGFloat = expanded ? 1 : -1
        check(outcome(0, direction * 500) == .toggle, "Full drag past endpoint")
        check(outcome(0, -direction * 500) == .restore, "Wrong vertical direction")
        check(outcome(-140, 10) == .page(forward: true), "Swipe left")
        check(outcome(140, -10) == .page(forward: false), "Swipe right")
        check(outcome(0, 0) == .restore, "Return to touch origin")
        check(metrics.outcome(translation: CGSize(width: 5, height: 0),
                              predicted: CGSize(width: 500, height: 0)) == .restore, "Tap jitter")
    }
}

@main
struct PlaybackPlannerTestsMain {
    static func main() {
        testPlayerGestures()
        testCrossfadeMath()
        testCrossfadeEntry()
        testSequentialQueueLookahead()
        testShuffleLookaheadAndCycleWrap()
        testQueueSessionSnapshotPersistence()
        print("PlaybackPlannerTests OK")
    }
}
