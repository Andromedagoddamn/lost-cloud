import Foundation

private func check(_ condition: @autoclosure () -> Bool, _ message: String) {
    if !condition() {
        fputs("FAIL: \(message)\n", stderr)
        exit(1)
    }
}

private struct TestTrack: Codable, Equatable, Hashable, Sendable {
    let id: String
    let title: String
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
    check(PlaybackSettings.parseCrossfade("0", allowZero: true) == 0, "Allow explicit zero when requested")
    check(PlaybackSettings.parseCrossfade("0,00", allowZero: true) == 0, "Allow decimal zero when requested")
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
    let tracks = (0..<5).map { TestTrack(id: "t\($0)", title: "Track \($0)") }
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
          let decoded = try? JSONDecoder().decode(QueueSessionSnapshot<TestTrack>.self, from: encoded),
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
    let empty = QueueSessionSnapshot<TestTrack>(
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

// MARK: - 02 Queue, Manual Up Next, Shuffle/Repeat Matrix, Duplicates, Persistence V2 & Sleep Timer Tests

private func testManualPlayNextOrderAndClear() {
    let a = TestTrack(id: "A", title: "A")
    let b = TestTrack(id: "B", title: "B")
    let c = TestTrack(id: "C", title: "C")
    let x = TestTrack(id: "X", title: "X")
    let y = TestTrack(id: "Y", title: "Y")

    // Starting playNext from empty launches that track
    var emptyState = PlaybackQueueState<TestTrack>()
    check(emptyState.playNext(x) == true, "playNext on empty queue should start playback")
    check(emptyState.current?.item == x && emptyState.manualQueue.isEmpty, "Empty playNext sets current")

    // Acceptance #1: A -> B -> C; insert X then Y => A -> Y -> X -> B -> C
    var state = PlaybackQueueState<TestTrack>()
    state.setQueue(items: [a, b, c], startIndex: 0, shuffle: false, repeatMode: .off)
    check(state.playNext(x) == false, "playNext with active track inserts manually")
    check(state.playNext(y) == false, "Second playNext prepends to front of Up Next")
    check(state.manualQueue.map(\.item) == [y, x], "Manual queue order must be [Y, X]")
    check(state.upcomingSourceEntries.map(\.item) == [b, c], "Source queue remains [B, C]")

    // Verify full playback order A -> Y -> X -> B -> C
    var playback = state
    var played = [playback.current!.item]
    while case .advance(let entry) = playback.advance(automatically: true, sleepTimer: .off) {
        played.append(entry.item)
    }
    check(played == [a, y, x, b, c], "Expected A -> Y -> X -> B -> C, got \(played.map(\.id))")
    check(playback.history.map(\.item) == [a, y, x, b], "History records actually played positions")

    // Clearing manual queue while on A returns directly to B -> C
    var cleared = state
    cleared.clearManual()
    check(cleared.manualQueue.isEmpty, "clearManual empties only manual insertions")
    check(cleared.upcomingSourceEntries.map(\.item) == [b, c], "Source list unaffected by clearManual")
    if case .advance(let nextAfterClear) = cleared.advance(automatically: true, sleepTimer: .off) {
        check(nextAfterClear.item == b, "After clearing manual queue, B plays after A")
    } else {
        check(false, "Expected B after clearing manual queue")
    }

    // Repeat-all must NOT re-insert manual tracks on the next cycle
    var repeatState = PlaybackQueueState<TestTrack>()
    repeatState.setQueue(items: [a, b, c], startIndex: 0, shuffle: false, repeatMode: .all)
    repeatState.playNext(x)
    repeatState.playNext(y)
    var sequence: [String] = [repeatState.current!.item.id]
    for _ in 0..<7 {
        if case .advance(let next) = repeatState.advance(automatically: true, sleepTimer: .off) {
            sequence.append(next.item.id)
        }
    }
    check(sequence == ["A", "Y", "X", "B", "C", "A", "B", "C"],
          "Repeat-all must not re-insert manual items: got \(sequence)")
}

private func testAutoAndManualTransitionsAllModes() {
    let tracks = ["A", "B", "C", "D"].map { TestTrack(id: $0, title: $0) }

    // 1. Sequential mode across .off, .one, .all
    for mode in PlaybackRepeatMode.allCases {
        var state = PlaybackQueueState<TestTrack>()
        state.setQueue(items: tracks, startIndex: 1, shuffle: false, repeatMode: mode) // current = B
        let versionBefore = state.version
        let viewed1 = state.upcomingSourceEntries.map(\.entryID)
        let viewed2 = state.upcomingSourceEntries.map(\.entryID)
        check(viewed1 == viewed2 && state.version == versionBefore, "Viewing queue must never mutate or consume")

        let autoAction = state.automaticAction(sleepTimer: .off)
        let manualNext = state.peekManualForward()
        if mode == .one {
            check(autoAction == .repeatCurrent(state.current!), "Repeat-one automatic repeats current")
            check(manualNext?.item == tracks[2], "Repeat-one manual advances to C")
        } else {
            check(autoAction == .advance(state.upcomingSourceEntries[0]), "Normal/repeat-all automatic advances to C")
            check(manualNext?.item == tracks[2], "Normal/repeat-all manual advances to C")
        }

        // At last item D:
        var tail = PlaybackQueueState<TestTrack>()
        tail.setQueue(items: tracks, startIndex: 3, shuffle: false, repeatMode: mode)
        switch mode {
        case .off:
            check(tail.automaticAction(sleepTimer: .off) == .stop, "Normal mode stops at end")
            check(tail.peekManualForward() == nil, "Normal mode disables manual next at end")
        case .one:
            check(tail.automaticAction(sleepTimer: .off) == .repeatCurrent(tail.current!), "Repeat-one loops D automatically")
            check(tail.peekManualForward() == nil, "Repeat-one has no manual next at end of queue")
        case .all:
            check(tail.upcomingSourceEntries.map(\.item) == tracks, "Repeat-all displays next cycle at end")
            if case .advance(let entry) = tail.automaticAction(sleepTimer: .off) {
                check(entry.item == tracks[0], "Repeat-all wraps automatically to A")
            } else {
                check(false, "Repeat-all must advance at end")
            }
            check(tail.peekManualForward()?.item == tracks[0], "Repeat-all manual forward wraps to A")
        }
    }

    // 2. Shuffle mode across .off, .one, .all (non-mutating view + cycle wrap without back-to-back duplicates)
    for _ in 0..<40 {
        var shuffled = PlaybackQueueState<TestTrack>()
        shuffled.setQueue(items: tracks, startIndex: 0, shuffle: true, repeatMode: .all)
        let manualX = TestTrack(id: "X", title: "X")
        shuffled.playNext(manualX)

        // Viewing repeatedly never changes shuffle order
        let snapshot1 = shuffled.upcomingSourceEntries.map(\.entryID)
        let snapshot2 = shuffled.upcomingSourceEntries.map(\.entryID)
        check(snapshot1 == snapshot2 && snapshot1.count == 3, "Shuffle view is stable and non-mutating")

        // Toggling shuffle keeps manual queue intact
        shuffled.setShuffle(false)
        check(shuffled.manualQueue.map(\.item) == [manualX], "Disabling shuffle preserves manual queue")
        shuffled.setShuffle(true)
        check(shuffled.manualQueue.map(\.item) == [manualX], "Enabling shuffle preserves manual queue")

        // Advance through manual X and entire first shuffled cycle
        check(shuffled.peekManualForward()?.item == manualX, "Manual insertion comes before shuffled source")
        _ = shuffled.advance(automatically: true, sleepTimer: .off) // -> X
        check(shuffled.current?.item == manualX, "Now playing X")

        let firstCycleOrder = shuffled.upcomingSourceEntries.map(\.entryID)
        for expectedID in firstCycleOrder {
            check(shuffled.peekManualForward()?.entryID == expectedID, "Manual peek matches displayed shuffle order")
            if case .advance(let next) = shuffled.advance(automatically: true, sleepTimer: .off) {
                check(next.entryID == expectedID, "Automatic advance matches displayed shuffle order")
            } else {
                check(false, "Expected shuffle entry")
            }
        }
        // Now at end of first shuffled cycle with repeat-all: next cycle must avoid back-to-back duplicate!
        let lastOfCycle1 = shuffled.current!.entryID
        let firstOfCycle2 = shuffled.peekManualForward()!.entryID
        check(firstOfCycle2 != lastOfCycle1, "Shuffle repeat-all must avoid back-to-back repeat across cycle boundary")

        // Turning repeat off at end of cycle removes future cycle; turning repeat off mid-cycle preserves unfinished cycle
        var midShuffle = PlaybackQueueState<TestTrack>()
        midShuffle.setQueue(items: tracks, startIndex: 0, shuffle: true, repeatMode: .all)
        let unfinished = midShuffle.upcomingSourceEntries.map(\.entryID)
        midShuffle.setRepeatMode(.off)
        check(midShuffle.upcomingSourceEntries.map(\.entryID) == unfinished,
              "Disabling repeat-all preserves unfinished shuffle cycle order")
        check(midShuffle.nextCycleIDs.isEmpty, "Disabling repeat-all clears future cycles")

        // Repeat-one with shuffle: automatic loops current, manual follows shuffled order
        midShuffle.setRepeatMode(.one)
        check(midShuffle.automaticAction(sleepTimer: .off) == .repeatCurrent(midShuffle.current!),
              "Shuffle + repeat-one repeats current automatically")
        check(midShuffle.peekManualForward()?.entryID == unfinished[0],
              "Shuffle + repeat-one manual next uses shuffled queue order")
    }
}

private func testDuplicateEntriesIndependentEditingAndJump() {
    let a = TestTrack(id: "A", title: "Alpha")
    let b = TestTrack(id: "B", title: "Beta")
    let c = TestTrack(id: "C", title: "Gamma")
    let x = TestTrack(id: "X", title: "Extra")

    // Source list with duplicate track A: [A1, B, A2, C]
    var state = PlaybackQueueState<TestTrack>()
    state.setQueue(items: [a, b, a, c], startIndex: 0, shuffle: false, repeatMode: .off)
    let a1ID = state.current!.entryID
    let bID = state.upcomingSourceEntries[0].entryID
    let a2ID = state.upcomingSourceEntries[1].entryID
    let cID = state.upcomingSourceEntries[2].entryID
    check(a1ID != a2ID, "Duplicate tracks must receive distinct entryIDs")

    // Insert two copies of X into manual queue: [X2, X1]
    state.playNext(x)
    let x1ID = state.manualQueue[0].entryID
    state.playNext(x)
    let x2ID = state.manualQueue[0].entryID
    check(x1ID != x2ID, "Duplicate manual entries must receive distinct entryIDs")

    // Reorder duplicate manual items independently: [X2, X1] -> [X1, X2]
    state.moveManual(fromOffsets: IndexSet(integer: 1), toOffset: 0)
    check(state.manualQueue.map(\.entryID) == [x1ID, x2ID], "Duplicate manual items reorder independently")

    // Delete X1 without affecting X2
    state.removeManual(entryID: x1ID)
    check(state.manualQueue.map(\.entryID) == [x2ID], "Deleting one duplicate manual entry keeps the other")

    // Add another X3 before X2: [X3, X2], then jump to X2 -> X3 is skipped and removed, source anchor stays at A1
    state.playNext(x)
    let x3ID = state.manualQueue[0].entryID
    check(state.manualQueue.map(\.entryID) == [x3ID, x2ID], "Prepended X3 before X2")
    let jumpedManual = state.jumpToEntry(id: x2ID)
    check(jumpedManual?.entryID == x2ID, "Jumping to X2 lands on exact entryID")
    check(state.manualQueue.isEmpty, "Skipped manual entry X3 removed from Up Next")
    check(state.upcomingSourceEntries.map(\.entryID) == [bID, a2ID, cID], "Source anchor preserved after manual jump")

    // Re-add a manual item, then jump directly to A2 in source list -> manual item removed, lands on A2 (not A1!), next is C!
    state.playNext(x)
    check(state.manualQueue.count == 1, "Manual item queued")
    let jumpedA2 = state.jumpToEntry(id: a2ID)
    check(jumpedA2?.entryID == a2ID, "Jumping to duplicate track A2 targets A2 entryID, not A1")
    check(state.manualQueue.isEmpty, "Jumping into source list clears skipped manual items")
    check(state.upcomingSourceEntries.map(\.entryID) == [cID], "After jumping to A2, next track is C")

    // Reorder and delete in source list with duplicate items
    var editSource = PlaybackQueueState<TestTrack>()
    editSource.setQueue(items: [a, a, b, c], startIndex: 0, shuffle: false, repeatMode: .all)
    let dupA = editSource.upcomingSourceEntries[0].entryID
    let srcB = editSource.upcomingSourceEntries[1].entryID
    let srcC = editSource.upcomingSourceEntries[2].entryID
    editSource.moveUpcomingSource(fromOffsets: IndexSet(integer: 2), toOffset: 0)
    check(editSource.upcomingSourceEntries.map(\.entryID) == [srcC, dupA, srcB], "Source list reorder reflected immediately")
    editSource.removeUpcomingSource(entryID: dupA)
    check(editSource.upcomingSourceEntries.map(\.entryID) == [srcC, srcB], "Deleting duplicate A removes only that entryID")
    check(editSource.current?.item == a, "Current A remains unaffected when duplicate A is deleted")

    // History & stepBackward across manual insertion and repeat-all cycle boundary
    var hist = PlaybackQueueState<TestTrack>()
    hist.setQueue(items: [a, b], startIndex: 0, shuffle: false, repeatMode: .all)
    hist.playNext(x)
    _ = hist.advance(automatically: true, sleepTimer: .off) // A -> X
    _ = hist.advance(automatically: true, sleepTimer: .off) // X -> B
    _ = hist.advance(automatically: true, sleepTimer: .off) // B -> A (cycle 2)
    check(hist.history.map(\.item) == [a, x, b], "History stores exact played sequence [A, X, B]")

    let back1 = hist.stepBackward() // A (cycle 2) -> B (end of cycle 1)
    check(back1?.item == b, "Step back from cycle 2 returns to B")
    check(hist.isShowingNextCycleInUpcoming, "Stepping back across repeat-all boundary restores next-cycle state")
    let forward1 = hist.advance(automatically: false, sleepTimer: .off)
    if case .advance(let entry) = forward1 {
        check(entry.item == a, "Stepping forward again re-enters cycle 2 at A")
    } else {
        check(false, "Expected advance back to A")
    }

    _ = hist.stepBackward() // -> B
    let backToManual = hist.stepBackward() // -> X
    check(backToManual?.item == x, "Step back returns to played manual track X")
    let backToStart = hist.stepBackward() // -> A
    check(backToStart?.item == a, "Step back from X returns to A")
    check(hist.manualQueue.map(\.item) == [x], "Stepping back over X restores X to front of Up Next")
}

private func testPreloadCount() {
    let suite = "PreloadTest." + UUID().uuidString
    let defaults = UserDefaults(suiteName: suite)!
    defer { defaults.removePersistentDomain(forName: suite) }
    func saved() -> Int { PlaybackSettings.savedPreloadCount(in: defaults) }
    check(saved() == 3, "Default preload count")
    defaults.set(false, forKey: PlaybackSettings.preloadKey)
    check(saved() == 0, "Legacy disabled")
    defaults.set(true, forKey: PlaybackSettings.preloadKey)
    check(saved() == 3, "Legacy enabled")
    var state = PlaybackQueueState<TestTrack>()
    let items = (0...20).map { TestTrack(id: String($0), title: String($0)) }
    state.setQueue(items: items, startIndex: 0, shuffle: false, repeatMode: .off)
    for count in -1...16 {
        defaults.set(count, forKey: PlaybackSettings.preloadCountKey)
        let expected = min(15, max(count, 0))
        check(saved() == expected, "Persisted count and bounds")
        let upcoming = state.upcomingPreloadItems(limit: saved(), resourceKey: \.id)
        check(upcoming == Array(items.dropFirst().prefix(expected)), "Preload window and order")
    }
}

private func testPreloadDeduplication() {
    let a = TestTrack(id: "A", title: "A")
    let x = TestTrack(id: "X", title: "X")
    let y = TestTrack(id: "Y", title: "Y")
    let z = TestTrack(id: "Z", title: "Z")

    var state = PlaybackQueueState<TestTrack>()
    state.setQueue(items: [a, a, y, x, z], startIndex: 0, shuffle: false, repeatMode: .off)
    state.playNext(x)
    state.playNext(x)

    // UI preserves every duplicate entry independently
    check(state.manualQueue.count == 2, "Both duplicate manual entries stay in UI")
    check(state.upcomingSourceEntries.count == 4, "All 4 upcoming source entries stay in UI")

    // Preload collapses identical resource IDs and excludes currently streaming A
    let preload = state.upcomingPreloadItems(limit: 3, sleepTimer: .off, resourceKey: \.id)
    check(preload.map(\.id) == ["X", "Y", "Z"], "Preload must deduplicate identical resources: got \(preload.map(\.id))")

    // End-of-track sleep timer disables automatic preload lookahead
    let preloadEndOfTrack = state.upcomingPreloadItems(limit: 3, sleepTimer: .endOfTrack, resourceKey: \.id)
    check(preloadEndOfTrack.isEmpty, "End-of-track sleep timer must not schedule next-track preloads")
}

private func checkV3RoundTrip(
    _ state: PlaybackQueueState<TestTrack>, server: String,
    library: [String: TestTrack], position: Double
) {
    let encoder = JSONEncoder()
    let snapshot = state.makeSnapshotV3(server: server, resourceKey: \.id, isInLibrary: { library[$0] != nil })!
    let data = try! encoder.encode(snapshot)
    let checkpoint = try! encoder.encode(state.makeCheckpoint(server: server, position: position)!)
    let restored = PlaybackQueueState<TestTrack>.restore(
        sessionData: data, checkpointData: checkpoint, server: server,
        resourceKey: \.id, trackLookup: { library[$0] }
    )!
    let loaded = restored.state
    check(restored.migration == .none, "A V3 session should not be rewritten on every launch")
    check(loaded.version == state.version && restored.position == position, "V3 checkpoint and queue version")
    check(loaded.current == state.current && loaded.sourceAnchorID == state.sourceAnchorID, "V3 current and anchor")
    check(loaded.sourceEntries == state.sourceEntries, "V3 source tracks and duplicate entry identities")
    check(loaded.manualQueue == state.manualQueue && loaded.history == state.history, "V3 manual queue and history")
    check(loaded.upcomingSourceIDs == state.upcomingSourceIDs && loaded.nextCycleIDs == state.nextCycleIDs,
          "V3 preserves both playback orders exactly")
    check(loaded.shuffle == state.shuffle && loaded.repeatMode == state.repeatMode, "V3 playback modes")
}

private func testPersistenceV3() {
    let server = "https://lostcloud.example/"
    let a = TestTrack(id: "A", title: "Library Alpha")
    let b = TestTrack(id: "B", title: "Library Beta")
    let c = TestTrack(id: "C", title: "Library Gamma")
    let x = TestTrack(id: "X", title: "Search result")
    let library = [a.id: a, b.id: b, c.id: c]
    let encoder = JSONEncoder()
    var state = PlaybackQueueState<TestTrack>()
    check(state.makeSnapshotV3(server: server, resourceKey: \.id, isInLibrary: { _ in true }) == nil,
          "Empty queue has no V3 snapshot")
    state.setQueue(items: [a, a, b, x, c], startIndex: 0, shuffle: false, repeatMode: .all)
    state.advance(automatically: false, sleepTimer: .off)
    state.playNext(x)
    state.playNext(b)
    checkV3RoundTrip(state, server: server, library: library, position: 19.25)
    let snapshot = state.makeSnapshotV3(server: server, resourceKey: \.id, isInLibrary: { library[$0] != nil })!
    let data = try! encoder.encode(snapshot)
    let decoded = try! JSONDecoder().decode(QueueSessionSnapshotV3<TestTrack>.self, from: data)
    check(decoded.formatVersion == 3 && decoded.embeddedTracks == [x.id: x], "Only embed missing tracks, once per ID")
    check(!String(decoding: data, as: UTF8.self).contains("Library "), "Omit library metadata from every queue section")
    let checkpoint = try! encoder.encode(state.makeCheckpoint(server: server, position: 19.25)!)
    func restore(_ bytes: Data, _ cp: Data?, _ catalog: [String: TestTrack]) -> RestoredQueueSession<TestTrack>? {
        PlaybackQueueState<TestTrack>.restore(
            sessionData: bytes, checkpointData: cp, server: server,
            resourceKey: \.id, trackLookup: { catalog[$0] }
        )
    }

    let preview = PlaybackQueueState<TestTrack>.restore(
        sessionData: nil, checkpointData: checkpoint, server: server, resourceKey: \.id
    )!
    check(preview.state.current == state.current && preview.position == 19.25, "Checkpoint-only launch keeps the second A")
    check(preview.state.sourceEntries.count == 1 && preview.state.version == state.version, "Checkpoint has one item")
    let updated = TestTrack(id: a.id, title: "New title")
    let refreshed = restore(data, checkpoint, [a.id: updated, c.id: c])!
    check(refreshed.state.current?.item == updated && refreshed.state.history.first?.item == updated,
          "Use current library metadata even when the checkpoint has the old title")
    check(refreshed.state.sourceEntries.map(\.item) == [updated, updated, x, c], "Prune absent library IDs")
    check(refreshed.state.manualQueue.map(\.item) == [x], "Keep embedded manual tracks when the catalog changes")
    check(refreshed.state.upcomingSourceEntries.map(\.item) == [x, c], "Deleted sources must not shift indices")
    check(refreshed.state.nextCycleIDs == refreshed.state.sourceEntries.map(\.entryID), "Clean missing repeat IDs")
    let nowSaved = TestTrack(id: x.id, title: "Saved result")
    let saved = restore(data, nil, [a.id: a, x.id: nowSaved])!
    check(saved.state.manualQueue.first?.item == nowSaved, "Prefer library metadata over a stale embedded track")
    let noLibrary = restore(data, checkpoint, [:])!
    check(noLibrary.state.current == state.current && noLibrary.position == 19.25, "Matching checkpoint rescues missing current")
    check(noLibrary.state.manualQueue.map(\.item) == [x], "Non-library tracks survive with an empty catalog")
    for (id, version) in [(state.sourceEntries[0].entryID, state.version), (state.current!.entryID, state.version - 1)] {
        let stale = PlaybackCheckpoint(server: server, track: a, position: 100, entryID: id, queueVersion: version)
        check(restore(data, try! encoder.encode(stale), library)?.position == 0, "No V3 position across duplicate IDs or versions")
    }
    check(PlaybackQueueState<TestTrack>.restore(
        sessionData: data, checkpointData: checkpoint, server: "https://elsewhere.example/",
        resourceKey: \.id, trackLookup: { library[$0] }
    ) == nil, "V3 must be server-specific")

    var json = try! JSONSerialization.jsonObject(with: data) as! [String: Any]
    json["upcomingSourceIndices"] = [-1, 3, 3, 2000, 4]
    let repaired = restore(try! JSONSerialization.data(withJSONObject: json), nil, library)!
    check(repaired.state.upcomingSourceEntries.map(\.item) == [x, c], "Drop invalid or duplicate V3 indices")
    json["sourceTrackIDs"] = ["B"]
    check(restore(try! JSONSerialization.data(withJSONObject: json), nil, library) == nil,
          "Reject mismatched source ID arrays")
    check(restore(Data(data.prefix(12)), checkpoint, library)?.state.current == state.current,
          "Damaged session falls back to the checkpoint")

    state.advance(automatically: false, sleepTimer: .off)
    state.advance(automatically: false, sleepTimer: .off)
    state.setShuffle(true)
    state.playNext(a)
    check(state.current?.origin == .manual, "Exercise a manual current with a separate source anchor")
    checkV3RoundTrip(state, server: server, library: library, position: 7)
    checkV3RoundTrip(state, server: server, library: [:], position: 0)

    state.setQueue(items: [x, a, b, c], startIndex: 1, shuffle: false, repeatMode: .off)
    let deleted = state.makeSnapshotV3(server: server, resourceKey: \.id, isInLibrary: { _ in true })!
    let advanced = restore(try! encoder.encode(deleted), nil, [x.id: x, b.id: b, c.id: c])!
    check(advanced.state.current?.item == b && advanced.state.upcomingSourceEntries.map(\.item) == [c],
          "With no checkpoint or current track, advance once without replaying earlier entries")
}

private func testPersistenceV2DuplicatesVersionMismatchAndLegacyMigration() {
    let server = "https://lostcloud.example/"
    let a = TestTrack(id: "A", title: "Alpha")
    let b = TestTrack(id: "B", title: "Beta")
    let c = TestTrack(id: "C", title: "Gamma")
    let x = TestTrack(id: "X", title: "Extra")
    let encoder = JSONEncoder()

    // 1. Restore the SECOND of two identical tracks [A1, B, A2, C] with manual queue, history & exact position
    var original = PlaybackQueueState<TestTrack>()
    original.setQueue(items: [a, b, a, c], startIndex: 0, shuffle: false, repeatMode: .all)
    let a1ID = original.current!.entryID
    let a2ID = original.upcomingSourceEntries[1].entryID
    let cID = original.upcomingSourceEntries[2].entryID
    _ = original.jumpToEntry(id: a2ID)
    original.playNext(x)
    let xID = original.manualQueue[0].entryID

    let v2Snapshot = original.makeSnapshotV2(server: server)!
    let v2Data = try! encoder.encode(v2Snapshot)
    let matchingCheckpoint = original.makeCheckpoint(server: server, position: 47.5)!
    let matchingCheckpointData = try! encoder.encode(matchingCheckpoint)

    guard let restored = PlaybackQueueState<TestTrack>.restore(
        sessionData: v2Data,
        checkpointData: matchingCheckpointData,
        server: server,
        resourceKey: \.id
    ) else {
        check(false, "Expected v2 restore to succeed")
        return
    }
    check(!restored.migratedFromLegacy, "V2 restore should not report legacy migration")
    check(restored.migration == .v2, "Schedule a V3 rewrite for V2")
    checkV3RoundTrip(restored.state, server: server, library: [a.id: a, b.id: b, c.id: c], position: restored.position)
    check(restored.state.current?.entryID == a2ID, "Must restore the SECOND A (a2ID), not A1")
    check(restored.state.sourceAnchorID == a2ID, "Source anchor preserved on second A")
    check(restored.state.manualQueue.map(\.entryID) == [xID], "Manual queue preserved on restore")
    check(restored.state.upcomingSourceEntries.map(\.entryID) == [cID], "Remaining order preserved on restore")
    check(restored.state.history.map(\.entryID) == [a1ID], "Played history preserved on restore")
    check(restored.state.repeatMode == .all, "Repeat mode preserved on restore")
    check(abs(restored.position - 47.5) < 0.001, "Matching entryID & queueVersion restores exact position")

    // 2. Version mismatch MUST NOT transfer seconds onto a different queue version
    let staleVersionCheckpoint = PlaybackCheckpoint(
        server: server,
        track: a,
        position: 47.5,
        entryID: a2ID,
        queueVersion: original.version - 1
    )
    let staleVersionRestored = PlaybackQueueState<TestTrack>.restore(
        sessionData: v2Data,
        checkpointData: try! encoder.encode(staleVersionCheckpoint),
        server: server,
        resourceKey: \.id
    )
    check(staleVersionRestored?.state.current?.entryID == a2ID, "Snapshot current entry restored")
    check(staleVersionRestored?.position == 0, "Version mismatch must reset position to 0")

    // 3. EntryID mismatch (first A vs second A) MUST NOT transfer seconds onto another instance of same track
    let wrongInstanceCheckpoint = PlaybackCheckpoint(
        server: server,
        track: a,
        position: 47.5,
        entryID: a1ID,
        queueVersion: original.version
    )
    let wrongInstanceRestored = PlaybackQueueState<TestTrack>.restore(
        sessionData: v2Data,
        checkpointData: try! encoder.encode(wrongInstanceCheckpoint),
        server: server,
        resourceKey: \.id
    )
    check(wrongInstanceRestored?.state.current?.entryID == a2ID, "Still restores session's second A")
    check(wrongInstanceRestored?.position == 0, "EntryID mismatch must never transfer seconds across duplicates")

    // 4. Server mismatch is rejected
    let otherServer = PlaybackQueueState<TestTrack>.restore(
        sessionData: v2Data,
        checkpointData: matchingCheckpointData,
        server: "https://other.example/",
        resourceKey: \.id
    )
    check(otherServer == nil, "Different server must not restore session")

    // 5. Legacy V1 migration (valid index pointing to 2nd duplicate A, plus shuffle history & remaining order)
    let v1Dup = QueueSessionSnapshot(
        server: server,
        queue: [a, b, a, c],
        queueIndex: 2,
        shuffle: false,
        repeatMode: .off,
        shuffleHistory: [],
        shufflePosition: 0,
        shuffleRemaining: []
    )
    let legacyCheckpoint = PlaybackCheckpoint(server: server, track: a, position: 32.0)
    guard let migratedDup = PlaybackQueueState<TestTrack>.restore(
        sessionData: try! encoder.encode(v1Dup),
        checkpointData: try! encoder.encode(legacyCheckpoint),
        server: server,
        resourceKey: \.id
    ) else {
        check(false, "Legacy v1 duplicate migration should succeed")
        return
    }
    check(migratedDup.migratedFromLegacy, "Flagged as migrated from legacy v1")
    checkV3RoundTrip(migratedDup.state, server: server, library: [a.id: a, b.id: b, c.id: c], position: migratedDup.position)
    check(migratedDup.state.currentSourceIndex == 2, "Valid v1 index 2 preserved for duplicate track")
    check(migratedDup.state.upcomingSourceEntries.map(\.item) == [c], "Upcoming after migrated index 2 is [C]")
    check(abs(migratedDup.position - 32.0) < 0.001, "Legacy checkpoint matching v1 track preserves position")

    let v1Shuffle = QueueSessionSnapshot(
        server: server,
        queue: [a, b, c, x],
        queueIndex: 2,
        shuffle: true,
        repeatMode: .off,
        shuffleHistory: [0, 2],
        shufflePosition: 1,
        shuffleRemaining: [3, 1] // popLast order => 1 (B), then 3 (X)
    )
    guard let migratedShuffle = PlaybackQueueState<TestTrack>.restore(
        sessionData: try! encoder.encode(v1Shuffle),
        checkpointData: nil,
        server: server,
        resourceKey: \.id
    ) else {
        check(false, "Legacy v1 shuffle migration should succeed")
        return
    }
    check(migratedShuffle.state.current?.item == c, "Migrated shuffle current is C")
    checkV3RoundTrip(migratedShuffle.state, server: server, library: [a.id: a, b.id: b, c.id: c], position: 0)
    check(migratedShuffle.state.history.map(\.item) == [a], "Migrated shuffle history preserves played [A]")
    check(migratedShuffle.state.upcomingSourceEntries.map(\.item) == [b, x],
          "Migrated shuffle upcoming preserves popLast order [B, X]")

    // 6. Corrupted V1 indices repair safely without crashing
    let corruptedV1 = QueueSessionSnapshot(
        server: server,
        queue: [a, b, c],
        queueIndex: 99,
        shuffle: true,
        repeatMode: .all,
        shuffleHistory: [-5, 42],
        shufflePosition: 7,
        shuffleRemaining: [100, -1]
    )
    guard let repairedV1 = PlaybackQueueState<TestTrack>.restore(
        sessionData: try! encoder.encode(corruptedV1),
        checkpointData: nil,
        server: server,
        resourceKey: \.id
    ) else {
        check(false, "Corrupted v1 snapshot should repair cleanly")
        return
    }
    check(repairedV1.state.current?.item == a, "Corrupted v1 index falls back to index 0")
    check(repairedV1.state.upcomingSourceEntries.count == 2, "Corrupted v1 shuffle remaining rebuilt cleanly")
    check(!repairedV1.state.upcomingSourceEntries.map(\.item).contains(a), "Rebuilt shuffle excludes current")

    // 7. Corrupted V2 snapshot (dangling UUIDs, missing current) repairs safely without crashing
    let e1 = QueueEntry(item: a, origin: .source)
    let e2 = QueueEntry(item: b, origin: .source)
    let dangling = UUID()
    let corruptedV2 = QueueSessionSnapshotV2<TestTrack>(
        queueVersion: 4,
        server: server,
        current: nil,
        manualQueue: [],
        sourceEntries: [e1, e2],
        sourceAnchorID: dangling,
        upcomingSourceIDs: [dangling, e2.entryID, e2.entryID],
        nextCycleIDs: [dangling],
        history: [],
        shuffle: false,
        repeatMode: .all
    )
    guard let repairedV2 = PlaybackQueueState<TestTrack>.restore(
        sessionData: try! encoder.encode(corruptedV2),
        checkpointData: nil,
        server: server,
        resourceKey: \.id
    ) else {
        check(false, "Corrupted v2 snapshot with valid source entries should recover cleanly")
        return
    }
    check(repairedV2.state.current?.entryID == e1.entryID, "Missing current falls back to first source entry")
    check(repairedV2.state.upcomingSourceEntries.map(\.entryID) == [e2.entryID], "Dangling & duplicate upcoming IDs cleaned")
    check(repairedV2.state.nextCycleIDs.count == 2, "Repeat-all next cycle repaired")

    // 8. Empty V2 snapshot returns nil
    let emptyV2 = QueueSessionSnapshotV2<TestTrack>(
        queueVersion: 1,
        server: server,
        current: nil,
        manualQueue: [],
        sourceEntries: [],
        sourceAnchorID: nil,
        upcomingSourceIDs: [],
        nextCycleIDs: [],
        history: [],
        shuffle: false,
        repeatMode: .off
    )
    check(PlaybackQueueState<TestTrack>.restore(
        sessionData: try! encoder.encode(emptyV2),
        checkpointData: nil,
        server: server,
        resourceKey: \.id
    ) == nil, "Empty v2 snapshot must be rejected")
}

private func testSleepTimerAndPhaseContract() {
    // PlaybackPhase contract cases & Codable round-trip
    let phases: [PlaybackPhase] = [.idle, .loading, .playing, .paused, .failed]
    for phase in phases {
        let encoded = try! JSONEncoder().encode(phase)
        let decoded = try! JSONDecoder().decode(PlaybackPhase.self, from: encoded)
        check(decoded == phase, "PlaybackPhase round-trip failed for \(phase)")
    }

    // Presets cover 15, 30, 45, 60 min and endOfTrack
    check(SleepTimerOption.presets == [.minutes(15), .minutes(30), .minutes(45), .minutes(60), .endOfTrack],
          "Sleep timer presets must match specification")
    check(SleepTimerOption.off.title == "Выключить", "Off option title")
    check(SleepTimerOption.endOfTrack.title == "До конца трека", "End of track option title")

    let base = Date(timeIntervalSince1970: 1_700_000_000)
    let deadline15 = base.addingTimeInterval(15 * 60)
    let deadline60 = base.addingTimeInterval(60 * 60)

    check(SleepTimerMath.label(for: .off, deadline: nil, now: base) == nil, "Off timer has nil badge")
    check(SleepTimerMath.label(for: .endOfTrack, deadline: nil, now: base) == "До конца трека", "End of track badge")
    check(SleepTimerMath.label(for: .minutes(15), deadline: deadline15, now: base) == "15:00", "15 min badge")
    check(SleepTimerMath.label(for: .minutes(60), deadline: deadline60, now: base) == "60:00", "60 min badge")
    check(SleepTimerMath.label(for: .minutes(15), deadline: deadline15, now: base.addingTimeInterval(1)) == "14:59",
          "Countdown advances by seconds")
    check(SleepTimerMath.label(for: .minutes(15), deadline: deadline15, now: deadline15.addingTimeInterval(-0.2)) == "0:01",
          "Final sub-second stays 0:01 until expiry")
    check(SleepTimerMath.label(for: .minutes(15), deadline: deadline15, now: deadline15) == nil,
          "Expired timer returns nil badge")

    // Wall-clock expiry check (works across pause and background return)
    check(!SleepTimerMath.isExpired(option: .minutes(15), deadline: deadline15, now: deadline15.addingTimeInterval(-0.1)),
          "Not yet expired before deadline")
    check(SleepTimerMath.isExpired(option: .minutes(15), deadline: deadline15, now: deadline15),
          "Expired at exact deadline")
    check(SleepTimerMath.isExpired(option: .minutes(15), deadline: deadline15, now: deadline15.addingTimeInterval(120)),
          "Expired after returning from background")
    check(!SleepTimerMath.isExpired(option: .endOfTrack, deadline: nil, now: deadline15.addingTimeInterval(120)),
          "End-of-track timer does not expire by wall clock")

    // Smooth 3-second fade-out multiplier
    check(SleepTimerMath.volumeMultiplier(remaining: 10.0) == 1.0, "Full volume outside 3s fade window")
    check(SleepTimerMath.volumeMultiplier(remaining: 3.0) == 1.0, "Full volume at exact start of 3s fade window")
    check(SleepTimerMath.volumeMultiplier(remaining: 0.0) == 0.0, "Zero volume at expiry")
    check(SleepTimerMath.volumeMultiplier(remaining: -1.0) == 0.0, "Zero volume past expiry")
    var prevGain: Float = 1.0
    for step in 1...30 {
        let rem = 3.0 - Double(step) * 0.1
        let gain = SleepTimerMath.volumeMultiplier(remaining: rem)
        check(gain <= prevGain && gain >= 0.0 && gain <= 1.0, "Fade-out volume must decrease monotonically")
        prevGain = gain
    }

    // End-of-track overrides repeat-one, repeat-all, and manual queue automatically,
    // while manual forward still advances so timer transfers to the next track.
    let a = TestTrack(id: "A", title: "A")
    let b = TestTrack(id: "B", title: "B")
    let x = TestTrack(id: "X", title: "X")
    for mode in PlaybackRepeatMode.allCases {
        var state = PlaybackQueueState<TestTrack>()
        state.setQueue(items: [a, b], startIndex: 0, shuffle: false, repeatMode: mode)
        state.playNext(x)

        check(state.automaticAction(sleepTimer: .endOfTrack) == .pauseForSleepTimer,
              "End-of-track must pause before any repeat or manual queue (\(mode))")
        check(state.advance(automatically: true, sleepTimer: .endOfTrack) == .pauseForSleepTimer,
              "Automatic advance with end-of-track pauses without consuming queue (\(mode))")
        check(state.current?.item == a && state.manualQueue.map(\.item) == [x],
              "End-of-track pause leaves queue intact")

        check(state.peekManualForward()?.item == x, "Manual forward still sees X under end-of-track")
        if case .advance(let next) = state.advance(automatically: false, sleepTimer: .endOfTrack) {
            check(next.item == x, "Manual forward advances to X so timer transfers to X")
        } else {
            check(false, "Manual forward must advance under end-of-track")
        }
    }

    // Repeat mode cycle helper & accessibility labels
    check(PlaybackRepeatMode.off.next == .all && PlaybackRepeatMode.all.next == .one && PlaybackRepeatMode.one.next == .off,
          "PlaybackRepeatMode.next cycles off -> all -> one -> off")
    check(!PlaybackRepeatMode.off.accessibilityValue.isEmpty, "Repeat accessibility value non-empty")

    // Source index map consistency across mutations
    var idxState = PlaybackQueueState<TestTrack>()
    let items = ["1", "2", "3", "4"].map { TestTrack(id: $0, title: $0) }
    idxState.setQueue(items: items, startIndex: 0, shuffle: false, repeatMode: .all)
    let id3 = idxState.upcomingSourceEntries[1].entryID
    let id4 = idxState.upcomingSourceEntries[2].entryID
    idxState.moveUpcomingSource(fromOffsets: IndexSet(integer: 2), toOffset: 0)
    idxState.removeUpcomingSource(entryID: id3)
    check(idxState.currentSourceIndex == 0, "currentSourceIndex stays consistent after reorder/remove")
    check(idxState.upcomingSourceEntries.map(\.item.id) == ["4", "2"], "Upcoming entries reflect O(1) index map after reorder/remove")
    check(idxState.jumpToEntry(id: id4)?.item.id == "4", "jumpToEntry resolves moved entry via index map")
    check(idxState.currentSourceIndex == 1, "currentSourceIndex updates after jump to moved entry")
}

private func testPlaybackInterruptions() {
    var intent = PlaybackIntent.paused
    check(!intent.beginInterruption(wasSuspended: true), "Suspension on pause must not arm autoplay")
    check(!intent.beginInterruption(wasSuspended: false), "An interruption cannot override a manual pause")
    check(!intent.endInterruption(shouldResume: true), "Foreground after pause stays quiet")

    intent = .play
    check(!intent.beginInterruption(wasSuspended: true) && intent == .play, "Late suspension must not swallow Play")
    check(intent.beginInterruption(wasSuspended: false) && intent == .interrupted, "Call pauses an active player")
    check(!intent.beginInterruption(wasSuspended: false), "Duplicate interruption keeps resume intent")
    check(intent.endInterruption(shouldResume: true), "Resume after an allowed call end")
    check(!intent.endInterruption(shouldResume: true), "Resume permission is consumed once")

    intent = .play
    _ = intent.beginInterruption(wasSuspended: false)
    intent = .paused
    check(!intent.endInterruption(shouldResume: true), "Pause on lock screen cancels resume")
    intent = .play
    _ = intent.beginInterruption(wasSuspended: false)
    intent = .play
    check(!intent.endInterruption(shouldResume: true) && intent == .play,
          "Play works without an end event and a delayed end cannot restart the track")
    _ = intent.beginInterruption(wasSuspended: false)
    check(!intent.endInterruption(shouldResume: false) && intent == .paused, "No automatic resume without permission")
}

private func testPlaybackRecovery() {
    for intent in [PlaybackIntent.paused, .interrupted] {
        check(PlaybackRecovery.timeout(intent: intent, reachedEnd: false, readyButPaused: true) == nil,
              "Never restart on intentional silence")
    }
    check(PlaybackRecovery.timeout(intent: .play, reachedEnd: true, readyButPaused: true) == nil, "Leave end handling alone")
    let quick = PlaybackRecovery.timeout(intent: .play, reachedEnd: false, readyButPaused: true)!
    let network = PlaybackRecovery.timeout(intent: .play, reachedEnd: false, readyButPaused: false)!
    check(quick > 0 && quick < network && network >= 10, "A slow stream needs more time than a ready paused item")

    var recovery = PlaybackRecovery()
    func action(_ intent: PlaybackIntent, failed: Bool = false, direct: Bool = false, local: Bool = false) -> PlaybackRecovery.Action {
        recovery.nextAction(intent: intent, position: 72, failed: failed, isDirect: direct, localAvailable: local)
    }
    check(action(.paused, failed: true) == .waitForPlay, "A dead stream on pause must not start music")
    check(action(.interrupted, failed: true) == .waitForPlay, "A failed loader must respect interruptions")
    check(action(.play, local: true) == .rebuild, "Recover a stalled offline track without network access")
    recovery.recordProgress(72.01)
    check(action(.play, local: true) == .fail, "No rebuild loop when the clock barely moves")
    recovery.recordProgress(73)
    check(action(.play, failed: true) == .direct, "A later broken stream gets one fresh connection")
    check(action(.play, direct: true) == .fail, "A stalled fallback cannot retry forever")
    recovery.recordProgress(74)
    check(action(.play, failed: true, direct: true) == .fail, "Report a terminal direct-source error")
}

@main
struct PlaybackPlannerTestsMain {
    static func main() {
        testPlaybackInterruptions()
        testPlaybackRecovery()
        testPlayerGestures()
        testCrossfadeMath()
        testCrossfadeEntry()
        testSequentialQueueLookahead()
        testShuffleLookaheadAndCycleWrap()
        testQueueSessionSnapshotPersistence()
        testManualPlayNextOrderAndClear()
        testAutoAndManualTransitionsAllModes()
        testDuplicateEntriesIndependentEditingAndJump()
        testPreloadCount()
        testPreloadDeduplication()
        testPersistenceV2DuplicatesVersionMismatchAndLegacyMigration()
        testPersistenceV3()
        testSleepTimerAndPhaseContract()
        print("PlaybackPlannerTests OK")
    }
}
