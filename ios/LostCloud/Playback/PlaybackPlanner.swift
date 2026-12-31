import Foundation

enum PlaybackRepeatMode: String, CaseIterable, Codable, Sendable {
    case off, all, one

    var next: PlaybackRepeatMode {
        switch self {
        case .off: return .all
        case .all: return .one
        case .one: return .off
        }
    }

    var accessibilityValue: String {
        switch self {
        case .off: return "выключен"
        case .all: return "все треки"
        case .one: return "один трек"
        }
    }
}

enum PlaybackPhase: String, Equatable, Hashable, Codable, Sendable {
    case idle
    case loading
    case playing
    case paused
    case failed
}

/// An interruption is only permission to resume later. It never blocks an explicit Play.
enum PlaybackIntent: Equatable, Sendable {
    case paused, play, interrupted

    mutating func beginInterruption(wasSuspended: Bool) -> Bool {
        // Suspension is reported on wake, possibly after a new Play command.
        guard !wasSuspended, self == .play else { return false }
        self = .interrupted
        return true
    }

    mutating func endInterruption(shouldResume: Bool) -> Bool {
        guard self == .interrupted else { return false }
        self = .paused
        return shouldResume
    }
}

enum PlaybackSeek: Equatable {
    case waitingForItem
    case seeking(UUID)
}

/// One rebuild per stall. A momentary change to .playing is not proof of progress.
struct PlaybackRecovery {
    enum Action { case waitForPlay, rebuild, direct, fail }

    private var retriedAt: Double?

    mutating func recordProgress(_ position: Double) {
        if let retriedAt, position >= retriedAt + 0.5 { self.retriedAt = nil }
    }

    mutating func nextAction(
        intent: PlaybackIntent, position: Double, failed: Bool, isDirect: Bool, localAvailable: Bool
    ) -> Action {
        guard intent == .play else { return .waitForPlay }
        guard retriedAt == nil, !(failed && isDirect) else { return .fail }
        retriedAt = position
        return !failed && localAvailable ? .rebuild : .direct
    }

    static func timeout(intent: PlaybackIntent, reachedEnd: Bool, readyButPaused: Bool) -> TimeInterval? {
        guard intent == .play, !reachedEnd else { return nil }
        return readyButPaused ? 1.25 : 15
    }
}

enum SleepTimerOption: Equatable, Hashable, Sendable {
    case off
    case minutes(Int)
    case endOfTrack

    static let presets: [SleepTimerOption] = [
        .minutes(15),
        .minutes(30),
        .minutes(45),
        .minutes(60),
        .endOfTrack
    ]

    var durationSeconds: TimeInterval? {
        switch self {
        case .minutes(let value) where value > 0:
            return TimeInterval(value * 60)
        case .off, .minutes, .endOfTrack:
            return nil
        }
    }

    var title: String {
        switch self {
        case .off: return "Выключить"
        case .minutes(let minutes): return "\(minutes) мин"
        case .endOfTrack: return "До конца трека"
        }
    }
}

enum SleepTimerMath {
    static let fadeOutWindow: Double = 3.0

    static func remainingSeconds(deadline: Date, now: Date) -> Double {
        max(0, deadline.timeIntervalSince(now))
    }

    static func isExpired(option: SleepTimerOption, deadline: Date?, now: Date) -> Bool {
        guard case .minutes = option, let deadline else { return false }
        return deadline.timeIntervalSince(now) <= 0
    }

    /// Smoothly ramps volume down over the final `fadeWindow` seconds before sleep timer expiry.
    static func volumeMultiplier(remaining: Double, fadeWindow: Double = fadeOutWindow) -> Float {
        guard remaining.isFinite else { return 1.0 }
        guard fadeWindow > 0 else { return remaining > 0 ? 1.0 : 0.0 }
        if remaining <= 0 { return 0.0 }
        if remaining >= fadeWindow { return 1.0 }
        let ratio = min(1.0, max(0.0, remaining / fadeWindow))
        return Float(sin(ratio * (.pi * 0.5)))
    }

    static func label(for option: SleepTimerOption, deadline: Date?, now: Date) -> String? {
        switch option {
        case .off:
            return nil
        case .endOfTrack:
            return "До конца трека"
        case .minutes:
            guard let deadline else { return nil }
            let remaining = deadline.timeIntervalSince(now)
            guard remaining > 0 else { return nil }
            let totalSeconds = max(1, Int(ceil(remaining)))
            let minutes = totalSeconds / 60
            let seconds = totalSeconds % 60
            return String(format: "%d:%02d", minutes, seconds)
        }
    }
}

enum PlaybackSettings {
    static let crossfadeKey = "lostcloud.playback.crossfade"
    static let preloadKey = "lostcloud.playback.preload"
    static let defaultCrossfade: Double = 4.0
    static let crossfadeStep = 0.01
    static let maxCrossfade: Double = 12.0
    static let defaultPreloadCount = 3
    static let maxPreloadCount = 15
    static let preloadCountKey = "lostcloud.playback.preload.count"

    static func savedPreloadCount(in defaults: UserDefaults) -> Int {
        if defaults.object(forKey: preloadCountKey) != nil {
            return min(maxPreloadCount, max(0, defaults.integer(forKey: preloadCountKey)))
        }
        // Preserve the toggle from versions through 2.17.
        if defaults.object(forKey: preloadKey) != nil && !defaults.bool(forKey: preloadKey) { return 0 }
        return defaultPreloadCount
    }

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
    static func parseCrossfade(_ text: String, allowZero: Bool = false) -> Double? {
        let raw = text.trimmingCharacters(in: .whitespacesAndNewlines)
            .replacingOccurrences(of: ",", with: ".")
        let parts = raw.split(separator: ".", omittingEmptySubsequences: false)
        let lowerBound = allowZero ? 0.0 : crossfadeStep
        guard parts.count <= 2, parts.last?.isEmpty == false,
              parts.count == 1 || parts[1].count <= 2,
              parts.allSatisfy({ $0.utf8.allSatisfy { (48...57).contains($0) } }),
              let seconds = Double(raw), (lowerBound...maxCrossfade).contains(seconds)
        else { return nil }
        return clampCrossfade(seconds)
    }

    static func restoredCrossfade(_ last: Double) -> Double {
        let value = clampCrossfade(last)
        return value > 0 ? value : defaultCrossfade
    }
}

enum CrossfadeMath {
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

    /// Equal-power sine/cosine law keeps perceived loudness constant (`out^2 + in^2 == 1`).
    static func equalPowerGains(progress: Double) -> (outgoing: Float, incoming: Float) {
        let t = min(1.0, max(0.0, progress.isFinite ? progress : 1.0))
        let angle = t * (.pi * 0.5)
        return (Float(cos(angle)), Float(sin(angle)))
    }
}

// MARK: - Queue Entries, State Machine & Versioned Persistence

enum QueueEntryOrigin: String, Codable, Equatable, Hashable, Sendable {
    case source
    case manual
}

struct QueueEntry<Item: Codable>: Codable, Identifiable {
    let entryID: UUID
    var item: Item
    var origin: QueueEntryOrigin

    var id: UUID { entryID }

    init(entryID: UUID = UUID(), item: Item, origin: QueueEntryOrigin) {
        self.entryID = entryID
        self.item = item
        self.origin = origin
    }
}

extension QueueEntry: Equatable where Item: Equatable {}
extension QueueEntry: Hashable where Item: Hashable {}
extension QueueEntry: Sendable where Item: Sendable {}

enum QueueAutomaticAction<Item: Codable> {
    case stop
    case pauseForSleepTimer
    case repeatCurrent(QueueEntry<Item>)
    case advance(QueueEntry<Item>)
}

extension QueueAutomaticAction: Equatable where Item: Equatable {}

struct PlaybackCheckpoint<Item: Codable>: Codable {
    let server: String
    let track: Item
    let position: Double
    let entryID: UUID?
    let queueVersion: Int?

    init(server: String, track: Item, position: Double, entryID: UUID? = nil, queueVersion: Int? = nil) {
        self.server = server
        self.track = track
        self.position = position
        self.entryID = entryID
        self.queueVersion = queueVersion
    }
}

extension PlaybackCheckpoint: Sendable where Item: Sendable {}

struct QueueSessionSnapshotV2<Item: Codable>: Codable {
    static var currentFormatVersion: Int { 2 }

    let formatVersion: Int
    let queueVersion: Int
    let server: String
    let current: QueueEntry<Item>?
    let manualQueue: [QueueEntry<Item>]
    let sourceEntries: [QueueEntry<Item>]
    let sourceAnchorID: UUID?
    let upcomingSourceIDs: [UUID]
    let nextCycleIDs: [UUID]
    let history: [QueueEntry<Item>]
    let shuffle: Bool
    let repeatMode: PlaybackRepeatMode

    init(
        formatVersion: Int = 2,
        queueVersion: Int,
        server: String,
        current: QueueEntry<Item>?,
        manualQueue: [QueueEntry<Item>],
        sourceEntries: [QueueEntry<Item>],
        sourceAnchorID: UUID?,
        upcomingSourceIDs: [UUID],
        nextCycleIDs: [UUID],
        history: [QueueEntry<Item>],
        shuffle: Bool,
        repeatMode: PlaybackRepeatMode
    ) {
        self.formatVersion = formatVersion
        self.queueVersion = queueVersion
        self.server = server
        self.current = current
        self.manualQueue = manualQueue
        self.sourceEntries = sourceEntries
        self.sourceAnchorID = sourceAnchorID
        self.upcomingSourceIDs = upcomingSourceIDs
        self.nextCycleIDs = nextCycleIDs
        self.history = history
        self.shuffle = shuffle
        self.repeatMode = repeatMode
    }
}

/// Source UUIDs preserve duplicate instances. Both playback orders index the
/// original source arrays, so they don't repeat a UUID for each queued track.
struct QueueSessionSnapshotV3<Item: Codable>: Codable {
    static var currentFormatVersion: Int { 3 }

    let formatVersion: Int
    let queueVersion: Int
    let server: String
    let current: QueueEntry<String>
    let manualQueue: [QueueEntry<String>]
    let sourceEntryIDs: [UUID]
    let sourceTrackIDs: [String]
    let sourceAnchorID: UUID?
    let upcomingSourceIndices: [Int]
    let nextCycleIndices: [Int]
    let history: [QueueEntry<String>]
    let shuffle: Bool
    let repeatMode: PlaybackRepeatMode
    let embeddedTracks: [String: Item]

    /// Resolve indices before filtering missing tracks so a deletion never
    /// shifts the remaining order. Share V2's duplicate and anchor repairs.
    fileprivate func expanded(
        trackLookup: (String) -> Item?,
        resourceKey: (Item) -> String,
        checkpoint: PlaybackCheckpoint<Item>?
    ) -> QueueSessionSnapshotV2<Item>? {
        guard sourceEntryIDs.count == sourceTrackIDs.count else { return nil }
        // A matching checkpoint can rescue a current track deleted from the catalog.
        let fallback = checkpoint.flatMap {
            $0.entryID == current.entryID && $0.queueVersion == queueVersion ? $0.track : nil
        }
        func resolve(_ entry: QueueEntry<String>) -> QueueEntry<Item>? {
            let saved = entry.item == current.item ? fallback : nil
            guard let item = trackLookup(entry.item) ?? embeddedTracks[entry.item] ?? saved,
                  resourceKey(item) == entry.item else { return nil }
            return QueueEntry(entryID: entry.entryID, item: item, origin: entry.origin)
        }
        func entryID(at index: Int) -> UUID? {
            sourceEntryIDs.indices.contains(index) ? sourceEntryIDs[index] : nil
        }
        let sources = sourceEntryIDs.indices.compactMap { index in
            resolve(QueueEntry(entryID: sourceEntryIDs[index], item: sourceTrackIDs[index], origin: .source))
        }
        let manual = manualQueue.compactMap(resolve)
        var upcoming = upcomingSourceIndices.compactMap(entryID(at:))
        var playing = resolve(current)
        if playing == nil, manual.isEmpty {
            // If the current track vanished, consume the next playable entry exactly once.
            let available = Set(sources.map(\.entryID))
            if let next = upcoming.first(where: available.contains) {
                playing = sources.first { $0.entryID == next }
                upcoming.removeAll { $0 == next }
            }
        }
        return QueueSessionSnapshotV2(
            queueVersion: queueVersion, server: server, current: playing,
            manualQueue: manual, sourceEntries: sources,
            sourceAnchorID: sourceAnchorID,
            upcomingSourceIDs: upcoming,
            nextCycleIDs: nextCycleIndices.compactMap(entryID(at:)),
            history: history.compactMap(resolve), shuffle: shuffle, repeatMode: repeatMode
        )
    }
}

struct RestoredQueueSession<Item: Codable> {
    enum Migration: Sendable { case none, legacy, v2 }

    let state: PlaybackQueueState<Item>
    let position: Double
    let migration: Migration
    var migratedFromLegacy: Bool { migration == .legacy }
}

extension RestoredQueueSession: Sendable where Item: Sendable {}
extension PlaybackQueueState: Sendable where Item: Sendable {}

struct PlaybackQueueState<Item: Codable> {
    static var maxHistoryCount: Int { 200 }

    private(set) var version: Int = 0
    private(set) var current: QueueEntry<Item>?
    private(set) var manualQueue: [QueueEntry<Item>] = []
    private(set) var sourceEntries: [QueueEntry<Item>] = [] {
        didSet { rebuildSourceIndex() }
    }
    private(set) var sourceAnchorID: UUID?
    private(set) var upcomingSourceIDs: [UUID] = []
    private(set) var nextCycleIDs: [UUID] = []
    private(set) var history: [QueueEntry<Item>] = []
    private(set) var shuffle: Bool = false
    private(set) var repeatMode: PlaybackRepeatMode = .off

    /// Maintained automatically on `sourceEntries` mutations for O(1) peek/advance lookups at 120 Hz.
    private var sourceIndexMap: [UUID: Int] = [:]

    init() {}

    init(
        version: Int,
        current: QueueEntry<Item>?,
        manualQueue: [QueueEntry<Item>],
        sourceEntries: [QueueEntry<Item>],
        sourceAnchorID: UUID?,
        upcomingSourceIDs: [UUID],
        nextCycleIDs: [UUID],
        history: [QueueEntry<Item>],
        shuffle: Bool,
        repeatMode: PlaybackRepeatMode
    ) {
        self.version = version
        self.current = current
        self.manualQueue = manualQueue
        self.sourceEntries = sourceEntries
        self.sourceAnchorID = sourceAnchorID
        self.upcomingSourceIDs = upcomingSourceIDs
        self.nextCycleIDs = nextCycleIDs
        self.history = history
        self.shuffle = shuffle
        self.repeatMode = repeatMode
        rebuildSourceIndex()
    }

    private mutating func rebuildSourceIndex() {
        var map: [UUID: Int] = [:]
        map.reserveCapacity(sourceEntries.count)
        for (idx, entry) in sourceEntries.enumerated() {
            map[entry.entryID] = idx
        }
        sourceIndexMap = map
    }

    @inline(__always)
    private func sourceEntry(for id: UUID) -> QueueEntry<Item>? {
        guard let idx = sourceIndexMap[id], sourceEntries.indices.contains(idx) else { return nil }
        return sourceEntries[idx]
    }

    var isEmpty: Bool { current == nil }

    var currentSourceIndex: Int? {
        guard let anchor = sourceAnchorID else { return nil }
        return sourceIndexMap[anchor]
    }

    /// True when the current source pass has finished and `upcomingSourceEntries` displays the next cycle (repeat-all).
    var isShowingNextCycleInUpcoming: Bool {
        upcomingSourceIDs.isEmpty && repeatMode == .all && !nextCycleIDs.isEmpty
    }

    /// Read-only projection of upcoming tracks from the source list in playback order.
    var upcomingSourceEntries: [QueueEntry<Item>] {
        let ids = upcomingSourceIDs.isEmpty && repeatMode == .all ? nextCycleIDs : upcomingSourceIDs
        return ids.compactMap { sourceEntry(for: $0) }
    }

    /// Computes what will happen automatically when the current track ends, without mutating state.
    func automaticAction(sleepTimer: SleepTimerOption) -> QueueAutomaticAction<Item> {
        guard let current else { return .stop }
        if sleepTimer == .endOfTrack {
            return .pauseForSleepTimer
        }
        if repeatMode == .one {
            return .repeatCurrent(current)
        }
        if let next = peekForwardEntry() {
            return .advance(next)
        }
        return .stop
    }

    /// Computes what will happen on manual "Next" / forward swipe, without mutating state.
    func peekManualForward() -> QueueEntry<Item>? {
        guard current != nil else { return nil }
        return peekForwardEntry()
    }

    /// Computes the entry that `stepBackward()` / backward swipe will navigate to, without mutating state.
    func peekPrevious() -> QueueEntry<Item>? {
        guard current != nil else { return nil }
        if let lastPlayed = history.last {
            return lastPlayed
        }
        guard !shuffle, !sourceEntries.isEmpty else { return nil }
        if let anchorIndex = currentSourceIndex {
            if anchorIndex > 0 {
                return sourceEntries[anchorIndex - 1]
            }
            if repeatMode == .all && sourceEntries.count > 1 {
                return sourceEntries.last
            }
        }
        return nil
    }

    /// Returns up to `limit` deduplicated upcoming items for preloading, preserving playback order.
    func upcomingPreloadItems(
        limit: Int = PlaybackSettings.defaultPreloadCount,
        sleepTimer: SleepTimerOption = .off,
        resourceKey: (Item) -> String
    ) -> [Item] {
        guard limit > 0, let current else { return [] }
        if sleepTimer == .endOfTrack { return [] }

        let currentKey = resourceKey(current.item)
        var seen: Set<String> = [currentKey]
        var result: [Item] = []

        func appendIfNew(_ entry: QueueEntry<Item>) {
            let key = resourceKey(entry.item)
            guard seen.insert(key).inserted else { return }
            result.append(entry.item)
        }

        for entry in manualQueue {
            appendIfNew(entry)
            if result.count >= limit { return result }
        }

        for id in upcomingSourceIDs {
            if let entry = sourceEntry(for: id) {
                appendIfNew(entry)
                if result.count >= limit { return result }
            }
        }

        if repeatMode == .all {
            for id in nextCycleIDs {
                if let entry = sourceEntry(for: id) {
                    appendIfNew(entry)
                    if result.count >= limit { return result }
                }
            }
        }

        return result
    }

    // MARK: - Mutations

    mutating func clear() {
        version &+= 1
        current = nil
        manualQueue = []
        sourceEntries = []
        sourceAnchorID = nil
        upcomingSourceIDs = []
        nextCycleIDs = []
        history = []
    }

    mutating func setQueue(
        items: [Item],
        startIndex: Int,
        shuffle: Bool,
        repeatMode: PlaybackRepeatMode
    ) {
        self.shuffle = shuffle
        self.repeatMode = repeatMode
        guard !items.isEmpty else {
            clear()
            return
        }
        version &+= 1
        let clampedStart = items.indices.contains(startIndex) ? startIndex : 0
        let entries = items.map { QueueEntry(item: $0, origin: .source) }
        sourceEntries = entries
        manualQueue = []
        history = []
        current = entries[clampedStart]
        sourceAnchorID = entries[clampedStart].entryID
        rebuildUpcomingFromAnchor()
        rebuildNextCycle(force: true)
    }

    /// Inserts `item` at the front of "Up Next" ("Далее").
    /// Returns true if it started playback from an empty state.
    @discardableResult
    mutating func playNext(_ item: Item) -> Bool {
        if current == nil {
            setQueue(items: [item], startIndex: 0, shuffle: shuffle, repeatMode: repeatMode)
            return true
        }
        version &+= 1
        manualQueue.insert(QueueEntry(item: item, origin: .manual), at: 0)
        return false
    }

    mutating func setShuffle(_ enabled: Bool) {
        guard shuffle != enabled else { return }
        shuffle = enabled
        guard current != nil else { return }
        version &+= 1
        rebuildUpcomingFromAnchor()
        rebuildNextCycle(force: true)
    }

    mutating func setRepeatMode(_ mode: PlaybackRepeatMode) {
        guard repeatMode != mode else { return }
        repeatMode = mode
        guard current != nil else { return }
        version &+= 1
        if mode == .all {
            rebuildNextCycle(force: false)
        } else {
            nextCycleIDs = []
        }
    }

    /// Commits either an automatic end-of-track transition or a manual forward skip.
    @discardableResult
    mutating func advance(automatically: Bool, sleepTimer: SleepTimerOption) -> QueueAutomaticAction<Item> {
        guard let currentEntry = current else { return .stop }
        if automatically {
            if sleepTimer == .endOfTrack {
                return .pauseForSleepTimer
            }
            if repeatMode == .one {
                return .repeatCurrent(currentEntry)
            }
        }

        if !manualQueue.isEmpty {
            let nextEntry = manualQueue.removeFirst()
            pushHistory(currentEntry, unlessSameAs: nextEntry)
            current = nextEntry
            version &+= 1
            return .advance(nextEntry)
        }

        while !upcomingSourceIDs.isEmpty {
            let nextID = upcomingSourceIDs.removeFirst()
            if let nextEntry = sourceEntry(for: nextID) {
                pushHistory(currentEntry, unlessSameAs: nextEntry)
                current = nextEntry
                sourceAnchorID = nextEntry.entryID
                if repeatMode == .all {
                    rebuildNextCycle(force: false)
                }
                version &+= 1
                return .advance(nextEntry)
            }
        }

        if repeatMode == .all {
            rebuildNextCycle(force: false)
            while !nextCycleIDs.isEmpty {
                let nextID = nextCycleIDs.removeFirst()
                if let nextEntry = sourceEntry(for: nextID) {
                    pushHistory(currentEntry, unlessSameAs: nextEntry)
                    current = nextEntry
                    sourceAnchorID = nextEntry.entryID
                    upcomingSourceIDs = nextCycleIDs
                    nextCycleIDs = []
                    rebuildNextCycle(force: true)
                    version &+= 1
                    return .advance(nextEntry)
                }
            }
        }

        return .stop
    }

    /// Steps backward to the most recently played entry (or previous source entry if history is empty in sequential mode).
    @discardableResult
    mutating func stepBackward() -> QueueEntry<Item>? {
        guard let currentEntry = current else { return nil }

        if let prevEntry = history.popLast() {
            restoreEntryToFront(currentEntry)
            if prevEntry.origin == .source, upcomingSourceIDs.contains(prevEntry.entryID) {
                if repeatMode == .all {
                    nextCycleIDs = upcomingSourceIDs
                }
                upcomingSourceIDs = []
            }
            current = prevEntry
            if prevEntry.origin == .source, sourceIndexMap[prevEntry.entryID] != nil {
                sourceAnchorID = prevEntry.entryID
            } else {
                sourceAnchorID = history.last(where: { entry in
                    entry.origin == .source && sourceIndexMap[entry.entryID] != nil
                })?.entryID ?? sourceAnchorID
            }
            if repeatMode == .all {
                rebuildNextCycle(force: false)
            }
            version &+= 1
            return prevEntry
        }

        guard !shuffle, !sourceEntries.isEmpty, let anchorIndex = currentSourceIndex else { return nil }
        let targetIndex: Int
        if anchorIndex > 0 {
            targetIndex = anchorIndex - 1
        } else if repeatMode == .all && sourceEntries.count > 1 {
            targetIndex = sourceEntries.count - 1
        } else {
            return nil
        }

        let target = sourceEntries[targetIndex]
        restoreEntryToFront(currentEntry)
        current = target
        sourceAnchorID = target.entryID
        upcomingSourceIDs = Array(sourceEntries[(targetIndex + 1)...].map(\.entryID))
        if repeatMode == .all {
            rebuildNextCycle(force: true)
        }
        version &+= 1
        return target
    }

    /// Jumps directly to a future position by its unique `entryID`.
    @discardableResult
    mutating func jumpToEntry(id: UUID) -> QueueEntry<Item>? {
        guard let currentEntry = current else { return nil }

        if let manualIndex = manualQueue.firstIndex(where: { $0.entryID == id }) {
            let target = manualQueue[manualIndex]
            manualQueue.removeFirst(manualIndex + 1)
            pushHistory(currentEntry, unlessSameAs: target)
            current = target
            version &+= 1
            return target
        }

        if let upcomingIndex = upcomingSourceIDs.firstIndex(where: { $0 == id }),
           let target = sourceEntry(for: id) {
            manualQueue.removeAll()
            upcomingSourceIDs.removeFirst(upcomingIndex + 1)
            pushHistory(currentEntry, unlessSameAs: target)
            current = target
            sourceAnchorID = target.entryID
            if repeatMode == .all {
                rebuildNextCycle(force: false)
            }
            version &+= 1
            return target
        }

        if upcomingSourceIDs.isEmpty, repeatMode == .all,
           let nextIndex = nextCycleIDs.firstIndex(where: { $0 == id }),
           let target = sourceEntry(for: id) {
            manualQueue.removeAll()
            let remainingInNewCycle = Array(nextCycleIDs.dropFirst(nextIndex + 1))
            pushHistory(currentEntry, unlessSameAs: target)
            current = target
            sourceAnchorID = target.entryID
            upcomingSourceIDs = remainingInNewCycle
            nextCycleIDs = []
            rebuildNextCycle(force: true)
            version &+= 1
            return target
        }

        return nil
    }

    mutating func moveManual(fromOffsets source: IndexSet, toOffset destination: Int) {
        let before = manualQueue.map(\.entryID)
        Self.moveElements(&manualQueue, fromOffsets: source, toOffset: destination)
        if manualQueue.map(\.entryID) != before {
            version &+= 1
        }
    }

    mutating func removeManual(atOffsets offsets: IndexSet) {
        let before = manualQueue.count
        Self.removeElements(&manualQueue, atOffsets: offsets)
        if manualQueue.count != before {
            version &+= 1
        }
    }

    mutating func removeManual(entryID: UUID) {
        let before = manualQueue.count
        manualQueue.removeAll { $0.entryID == entryID }
        if manualQueue.count != before {
            version &+= 1
        }
    }

    mutating func clearManual() {
        guard !manualQueue.isEmpty else { return }
        manualQueue.removeAll()
        version &+= 1
    }

    mutating func moveUpcomingSource(fromOffsets source: IndexSet, toOffset destination: Int) {
        if !upcomingSourceIDs.isEmpty {
            let before = upcomingSourceIDs
            Self.moveElements(&upcomingSourceIDs, fromOffsets: source, toOffset: destination)
            guard upcomingSourceIDs != before else { return }
            if !shuffle {
                syncSequentialSourceOrderFromUpcoming()
            } else if repeatMode == .all {
                avoidBackToBackCycleBoundary()
            }
            version &+= 1
        } else if repeatMode == .all, !nextCycleIDs.isEmpty {
            let before = nextCycleIDs
            Self.moveElements(&nextCycleIDs, fromOffsets: source, toOffset: destination)
            guard nextCycleIDs != before else { return }
            if !shuffle {
                let reordered = nextCycleIDs.compactMap { sourceEntry(for: $0) }
                if reordered.count == sourceEntries.count {
                    sourceEntries = reordered
                }
            }
            version &+= 1
        }
    }

    mutating func removeUpcomingSource(atOffsets offsets: IndexSet) {
        let displayed = upcomingSourceEntries
        let idsToRemove = offsets.filter { displayed.indices.contains($0) }.map { displayed[$0].entryID }
        guard !idsToRemove.isEmpty else { return }
        for id in idsToRemove {
            removeSourceEntry(entryID: id)
        }
        version &+= 1
    }

    mutating func removeUpcomingSource(entryID: UUID) {
        guard upcomingSourceIDs.contains(entryID) || (isShowingNextCycleInUpcoming && nextCycleIDs.contains(entryID)) else {
            return
        }
        removeSourceEntry(entryID: entryID)
        version &+= 1
    }

    // MARK: - Snapshots & Migration

    func makeSnapshotV3(
        server: String,
        resourceKey: (Item) -> String,
        isInLibrary: (String) -> Bool
    ) -> QueueSessionSnapshotV3<Item>? {
        guard let current else { return nil }
        var embedded: [String: Item] = [:]
        func trackID(_ entry: QueueEntry<Item>) -> String {
            let id = resourceKey(entry.item)
            if !isInLibrary(id), embedded[id] == nil { embedded[id] = entry.item }
            return id
        }
        func reference(_ entry: QueueEntry<Item>) -> QueueEntry<String> {
            QueueEntry(entryID: entry.entryID, item: trackID(entry), origin: entry.origin)
        }
        return QueueSessionSnapshotV3(
            formatVersion: QueueSessionSnapshotV3<Item>.currentFormatVersion,
            queueVersion: version,
            server: server,
            current: reference(current),
            manualQueue: manualQueue.map(reference),
            sourceEntryIDs: sourceEntries.map(\.entryID),
            sourceTrackIDs: sourceEntries.map(trackID),
            sourceAnchorID: sourceAnchorID,
            upcomingSourceIndices: upcomingSourceIDs.compactMap { sourceIndexMap[$0] },
            nextCycleIndices: nextCycleIDs.compactMap { sourceIndexMap[$0] },
            history: history.map(reference),
            shuffle: shuffle,
            repeatMode: repeatMode,
            embeddedTracks: embedded
        )
    }

    func makeSnapshotV2(server: String) -> QueueSessionSnapshotV2<Item>? {
        guard current != nil else { return nil }
        return QueueSessionSnapshotV2(
            formatVersion: QueueSessionSnapshotV2<Item>.currentFormatVersion,
            queueVersion: version,
            server: server,
            current: current,
            manualQueue: manualQueue,
            sourceEntries: sourceEntries,
            sourceAnchorID: sourceAnchorID,
            upcomingSourceIDs: upcomingSourceIDs,
            nextCycleIDs: nextCycleIDs,
            history: history,
            shuffle: shuffle,
            repeatMode: repeatMode
        )
    }

    func makeCheckpoint(server: String, position: Double) -> PlaybackCheckpoint<Item>? {
        guard let current else { return nil }
        return PlaybackCheckpoint(
            server: server,
            track: current.item,
            position: position.isFinite ? max(0, position) : 0,
            entryID: current.entryID,
            queueVersion: version
        )
    }

    static func restore(
        sessionData: Data?,
        checkpointData: Data?,
        server: String,
        resourceKey: (Item) -> String,
        trackLookup: (String) -> Item? = { _ in nil }
    ) -> RestoredQueueSession<Item>? {
        let decoder = JSONDecoder()
        let checkpoint: PlaybackCheckpoint<Item>? = checkpointData
            .flatMap { try? decoder.decode(PlaybackCheckpoint<Item>.self, from: $0) }
            .flatMap { $0.server == server ? $0 : nil }

        if let sessionData {
            let snapshot: QueueSessionSnapshotV2<Item>?
            let migration: RestoredQueueSession<Item>.Migration
            if let v3 = try? decoder.decode(QueueSessionSnapshotV3<Item>.self, from: sessionData),
               v3.formatVersion == QueueSessionSnapshotV3<Item>.currentFormatVersion, v3.server == server {
                snapshot = v3.expanded(trackLookup: trackLookup, resourceKey: resourceKey, checkpoint: checkpoint)
                migration = .none
            } else {
                snapshot = try? decoder.decode(QueueSessionSnapshotV2<Item>.self, from: sessionData)
                migration = .v2
            }
            if let snapshot, snapshot.formatVersion == QueueSessionSnapshotV2<Item>.currentFormatVersion,
               snapshot.server == server, let state = sanitizedV2(snapshot) {
                let position: Double
                if let checkpoint,
                   let cpEntryID = checkpoint.entryID,
                   let cpVersion = checkpoint.queueVersion,
                   cpVersion == state.version,
                   cpEntryID == state.current?.entryID,
                   checkpoint.position.isFinite {
                    position = max(0, checkpoint.position)
                } else {
                    position = 0
                }
                return RestoredQueueSession(state: state, position: position, migration: migration)
            }

            if let v1 = try? decoder.decode(QueueSessionSnapshot<Item>.self, from: sessionData),
               v1.server == server,
               let migrated = migrateLegacyV1(v1, checkpoint: checkpoint, resourceKey: resourceKey) {
                return migrated
            }
        }

        if let checkpoint {
            let entryID = checkpoint.entryID ?? UUID()
            let entry = QueueEntry(entryID: entryID, item: checkpoint.track, origin: .source)
            let state = PlaybackQueueState(
                version: max(1, checkpoint.queueVersion ?? 1),
                current: entry,
                manualQueue: [],
                sourceEntries: [entry],
                sourceAnchorID: entryID,
                upcomingSourceIDs: [],
                nextCycleIDs: [],
                history: [],
                shuffle: false,
                repeatMode: .off
            )
            let pos = checkpoint.position.isFinite ? max(0, checkpoint.position) : 0
            return RestoredQueueSession(state: state, position: pos, migration: checkpoint.entryID == nil ? .legacy : .none)
        }

        return nil
    }

    // MARK: - Internal Helpers

    private func peekForwardEntry() -> QueueEntry<Item>? {
        if let manual = manualQueue.first {
            return manual
        }
        for id in upcomingSourceIDs {
            if let entry = sourceEntry(for: id) { return entry }
        }
        if repeatMode == .all {
            for id in nextCycleIDs {
                if let entry = sourceEntry(for: id) { return entry }
            }
            if !shuffle, let first = sourceEntries.first {
                return first
            }
        }
        return nil
    }

    private mutating func pushHistory(_ entry: QueueEntry<Item>, unlessSameAs next: QueueEntry<Item>) {
        guard entry.entryID != next.entryID else { return }
        history.append(entry)
        if history.count > Self.maxHistoryCount {
            history.removeFirst(history.count - Self.maxHistoryCount)
        }
    }

    private mutating func restoreEntryToFront(_ entry: QueueEntry<Item>) {
        if entry.origin == .manual {
            if manualQueue.first?.entryID != entry.entryID {
                manualQueue.insert(entry, at: 0)
            }
        } else if sourceIndexMap[entry.entryID] != nil {
            upcomingSourceIDs.removeAll { $0 == entry.entryID }
            upcomingSourceIDs.insert(entry.entryID, at: 0)
        }
    }

    private mutating func removeSourceEntry(entryID: UUID) {
        let wasAnchor = sourceAnchorID == entryID
        let anchorIndex = sourceIndexMap[entryID]
        sourceEntries.removeAll { $0.entryID == entryID }
        upcomingSourceIDs.removeAll { $0 == entryID }
        nextCycleIDs.removeAll { $0 == entryID }
        if wasAnchor {
            if let idx = anchorIndex, idx > 0, idx - 1 < sourceEntries.count {
                sourceAnchorID = sourceEntries[idx - 1].entryID
            } else {
                sourceAnchorID = nil
            }
        }
        if repeatMode == .all {
            rebuildNextCycle(force: false)
            if shuffle { avoidBackToBackCycleBoundary() }
        }
    }

    private mutating func avoidBackToBackCycleBoundary() {
        guard shuffle, repeatMode == .all, nextCycleIDs.count > 1,
              let lastBeforeCycle = upcomingSourceIDs.last ?? sourceAnchorID,
              nextCycleIDs.first == lastBeforeCycle,
              let swapIndex = nextCycleIDs.firstIndex(where: { $0 != lastBeforeCycle }) else { return }
        nextCycleIDs.swapAt(0, swapIndex)
    }

    private mutating func syncSequentialSourceOrderFromUpcoming() {
        let upcomingSet = Set(upcomingSourceIDs)
        let prefix = sourceEntries.filter { !upcomingSet.contains($0.entryID) }
        let suffix = upcomingSourceIDs.compactMap { sourceEntry(for: $0) }
        if prefix.count + suffix.count == sourceEntries.count {
            sourceEntries = prefix + suffix
            if repeatMode == .all {
                nextCycleIDs = sourceEntries.map(\.entryID)
            }
        }
    }

    private mutating func rebuildUpcomingFromAnchor() {
        guard !sourceEntries.isEmpty else {
            upcomingSourceIDs = []
            return
        }
        if shuffle {
            upcomingSourceIDs = sourceEntries
                .filter { $0.entryID != sourceAnchorID }
                .map(\.entryID)
                .shuffled()
        } else if let anchorIndex = currentSourceIndex {
            upcomingSourceIDs = Array(sourceEntries[(anchorIndex + 1)...].map(\.entryID))
        } else {
            upcomingSourceIDs = sourceEntries.map(\.entryID)
        }
    }

    private mutating func rebuildNextCycle(force: Bool) {
        guard repeatMode == .all, !sourceEntries.isEmpty else {
            nextCycleIDs = []
            return
        }
        if !force {
            let cleaned = nextCycleIDs.filter { sourceIndexMap[$0] != nil }
            if !cleaned.isEmpty {
                nextCycleIDs = cleaned
                return
            }
        }
        if shuffle {
            var cycle = sourceEntries.map(\.entryID).shuffled()
            let lastBeforeCycle = upcomingSourceIDs.last ?? sourceAnchorID
            if cycle.count > 1, let lastBeforeCycle, cycle.first == lastBeforeCycle,
               let swapIndex = cycle.firstIndex(where: { $0 != lastBeforeCycle }) {
                cycle.swapAt(0, swapIndex)
            }
            nextCycleIDs = cycle
        } else {
            nextCycleIDs = sourceEntries.map(\.entryID)
        }
    }

    private static func sanitizedV2(_ snapshot: QueueSessionSnapshotV2<Item>) -> PlaybackQueueState<Item>? {
        var seenSource = Set<UUID>()
        let uniqueSource = snapshot.sourceEntries.filter { seenSource.insert($0.entryID).inserted }
        var seenManual = Set<UUID>()
        let uniqueManual = snapshot.manualQueue.filter {
            !seenSource.contains($0.entryID) && seenManual.insert($0.entryID).inserted
        }

        let resolvedCurrent: QueueEntry<Item>
        var resolvedManual = uniqueManual
        if let existing = snapshot.current {
            resolvedCurrent = existing
        } else if !resolvedManual.isEmpty {
            resolvedCurrent = resolvedManual.removeFirst()
        } else if let firstSource = uniqueSource.first {
            resolvedCurrent = firstSource
        } else {
            return nil
        }

        let validSourceIDs = Set(uniqueSource.map(\.entryID))
        var resolvedAnchor: UUID?
        if resolvedCurrent.origin == .source, validSourceIDs.contains(resolvedCurrent.entryID) {
            resolvedAnchor = resolvedCurrent.entryID
        } else if let anchor = snapshot.sourceAnchorID, validSourceIDs.contains(anchor) {
            resolvedAnchor = anchor
        } else {
            resolvedAnchor = nil
        }

        func cleanIDs(_ ids: [UUID]) -> [UUID] {
            var seen = Set<UUID>()
            return ids.filter { validSourceIDs.contains($0) && seen.insert($0).inserted }
        }

        var upcoming = cleanIDs(snapshot.upcomingSourceIDs)
        let nextCycle = snapshot.repeatMode == .all ? cleanIDs(snapshot.nextCycleIDs) : []
        let history = Array(snapshot.history.suffix(Self.maxHistoryCount))

        if !snapshot.shuffle, !snapshot.upcomingSourceIDs.isEmpty, upcoming.isEmpty,
           let anchor = resolvedAnchor,
           let anchorIdx = uniqueSource.firstIndex(where: { $0.entryID == anchor }) {
            upcoming = Array(uniqueSource[(anchorIdx + 1)...].map(\.entryID))
        }

        var state = PlaybackQueueState(
            version: max(1, snapshot.queueVersion),
            current: resolvedCurrent,
            manualQueue: resolvedManual,
            sourceEntries: uniqueSource,
            sourceAnchorID: resolvedAnchor,
            upcomingSourceIDs: upcoming,
            nextCycleIDs: nextCycle,
            history: history,
            shuffle: snapshot.shuffle,
            repeatMode: snapshot.repeatMode
        )
        if state.repeatMode == .all {
            state.rebuildNextCycle(force: false)
        }
        return state
    }

    private static func migrateLegacyV1(
        _ v1: QueueSessionSnapshot<Item>,
        checkpoint: PlaybackCheckpoint<Item>?,
        resourceKey: (Item) -> String
    ) -> RestoredQueueSession<Item>? {
        guard !v1.queue.isEmpty else { return nil }

        let validIndex: Int
        let restoredPosition: Double
        let checkpointKey = checkpoint.map { resourceKey($0.track) }
        let safePos = checkpoint.map { $0.position.isFinite ? max(0, $0.position) : 0 } ?? 0

        if v1.queue.indices.contains(v1.queueIndex) {
            if let cpKey = checkpointKey {
                if resourceKey(v1.queue[v1.queueIndex]) == cpKey {
                    validIndex = v1.queueIndex
                    restoredPosition = safePos
                } else {
                    let matchingIndices = v1.queue.indices.filter { resourceKey(v1.queue[$0]) == cpKey }
                    if matchingIndices.count == 1 {
                        validIndex = matchingIndices[0]
                        restoredPosition = safePos
                    } else {
                        validIndex = v1.queueIndex
                        restoredPosition = 0
                    }
                }
            } else {
                validIndex = v1.queueIndex
                restoredPosition = 0
            }
        } else {
            if let cpKey = checkpointKey {
                let matchingIndices = v1.queue.indices.filter { resourceKey(v1.queue[$0]) == cpKey }
                if matchingIndices.count == 1 {
                    validIndex = matchingIndices[0]
                    restoredPosition = safePos
                } else {
                    validIndex = 0
                    restoredPosition = 0
                }
            } else {
                validIndex = 0
                restoredPosition = 0
            }
        }

        let sourceEntries = v1.queue.map { QueueEntry(item: $0, origin: .source) }
        let currentEntry = sourceEntries[validIndex]
        var historyEntries: [QueueEntry<Item>] = []
        var upcomingIDs: [UUID] = []

        if v1.shuffle {
            let validHistoryPosition = v1.shuffleHistory.indices.contains(v1.shufflePosition)
                && v1.shuffleHistory[v1.shufflePosition] == validIndex
            if validHistoryPosition {
                let pastIndices = v1.shuffleHistory[..<v1.shufflePosition].filter { sourceEntries.indices.contains($0) }
                historyEntries = Array(pastIndices.suffix(Self.maxHistoryCount)).map { sourceEntries[$0] }

                let forwardFromHistory = v1.shuffleHistory[(v1.shufflePosition + 1)...].filter { sourceEntries.indices.contains($0) }
                var legacyRemaining = v1.shuffleRemaining.filter { sourceEntries.indices.contains($0) }
                if v1.repeatMode == .all {
                    let extra = legacyRemaining.count - legacyRemaining.count % sourceEntries.count
                    if extra > 0 { legacyRemaining.removeFirst(extra) }
                }
                let combinedPlayOrder = Array(forwardFromHistory) + Array(legacyRemaining.reversed())
                var seen = Set<UUID>()
                for idx in combinedPlayOrder {
                    let id = sourceEntries[idx].entryID
                    if id != currentEntry.entryID && seen.insert(id).inserted {
                        upcomingIDs.append(id)
                    }
                }
            } else {
                upcomingIDs = sourceEntries
                    .filter { $0.entryID != currentEntry.entryID }
                    .map(\.entryID)
                    .shuffled()
            }
        } else {
            upcomingIDs = Array(sourceEntries[(validIndex + 1)...].map(\.entryID))
        }

        var state = PlaybackQueueState(
            version: 1,
            current: currentEntry,
            manualQueue: [],
            sourceEntries: sourceEntries,
            sourceAnchorID: currentEntry.entryID,
            upcomingSourceIDs: upcomingIDs,
            nextCycleIDs: [],
            history: historyEntries,
            shuffle: v1.shuffle,
            repeatMode: v1.repeatMode
        )
        if state.repeatMode == .all {
            state.rebuildNextCycle(force: true)
        }
        return RestoredQueueSession(state: state, position: restoredPosition, migration: .legacy)
    }

    private static func moveElements<T>(_ array: inout [T], fromOffsets source: IndexSet, toOffset destination: Int) {
        let validIndices = source.filter { array.indices.contains($0) }.sorted()
        guard !validIndices.isEmpty else { return }
        let clampedDest = min(max(0, destination), array.count)
        let moved = validIndices.map { array[$0] }
        let removedBeforeDest = validIndices.prefix { $0 < clampedDest }.count
        for index in validIndices.reversed() {
            array.remove(at: index)
        }
        let insertionIndex = min(array.count, max(0, clampedDest - removedBeforeDest))
        array.insert(contentsOf: moved, at: insertionIndex)
    }

    private static func removeElements<T>(_ array: inout [T], atOffsets offsets: IndexSet) {
        for index in offsets.filter({ array.indices.contains($0) }).sorted(by: >) {
            array.remove(at: index)
        }
    }
}

// MARK: - Legacy Queue Planner & V1 Snapshot (Preserved for Migration & Compatibility)

enum QueuePlanner {
    static func ensureShuffleLookahead(
        currentIndex: Int,
        queueCount: Int,
        repeatMode: PlaybackRepeatMode,
        history: [Int],
        position: Int,
        remaining: inout [Int],
        minimum: Int = PlaybackSettings.defaultPreloadCount
    ) {
        guard queueCount > 0 else { return }
        guard repeatMode == .all else {
            let extra = remaining.count - remaining.count % queueCount
            if extra > 0 { remaining.removeFirst(extra) }
            return
        }
        let historyAhead = max(0, history.count - 1 - position)
        while historyAhead + remaining.count < minimum {
            let lastScheduled: Int = {
                if let earliestInRemaining = remaining.first { return earliestInRemaining }
                if let lastHistory = history.last { return lastHistory }
                return currentIndex
            }()
            var cycle = Array(0..<queueCount).shuffled()
            if queueCount > 1, cycle.last == lastScheduled, let swapIdx = cycle.firstIndex(where: { $0 != lastScheduled }) {
                cycle.swapAt(swapIdx, cycle.count - 1)
            }
            remaining.insert(contentsOf: cycle, at: 0)
        }
    }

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
        if automatically && repeatMode == .one { return currentIndex }
        if shuffle {
            if position + 1 < history.count {
                let candidate = history[position + 1]
                return (0..<queueCount).contains(candidate) ? candidate : nil
            }
            if let candidate = remaining.last, (0..<queueCount).contains(candidate) { return candidate }
            if repeatMode == .all {
                return queueCount == 1 ? 0 : (0..<queueCount).first { $0 != currentIndex }
            }
            return nil
        } else {
            if currentIndex + 1 < queueCount { return currentIndex + 1 }
            return repeatMode == .all ? 0 : nil
        }
    }

    static func upcomingIndices(
        currentIndex: Int,
        queueCount: Int,
        shuffle: Bool,
        repeatMode: PlaybackRepeatMode,
        history: [Int],
        position: Int,
        remaining: [Int],
        limit: Int = PlaybackSettings.defaultPreloadCount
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

struct PlayerDragMetrics {
    enum Outcome: Equatable { case restore, toggle, page(forward: Bool) }

    let expanded: Bool
    let allowsPaging: Bool
    let pageWidth: CGFloat
    let verticalDistance: CGFloat
    var bidirectionalVertical: Bool = false

    func motion(for translation: CGSize) -> CGSize {
        let horizontal = allowsPaging ? translation.width : 0
        let vertical = bidirectionalVertical ? translation.height : (expanded ? max(0, translation.height) : min(0, translation.height))
        let total = abs(horizontal) + abs(vertical)
        guard total > 0 else { return .zero }
        let fraction = abs(horizontal) / total
        let weight = fraction * fraction * (3 - 2 * fraction)
        return CGSize(
            width: horizontal * (0.55 + 0.45 * weight),
            height: vertical * (1 - 0.45 * weight)
        )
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
