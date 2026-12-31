import Foundation

enum LyricsResult {
    case found(LyricsDocument), missing, failed
}

/// Keeps recently fetched lyrics and preferred provider choices in memory and on disk
/// so reopening lyrics (even after app restart or offline) is instantaneous.
@MainActor
final class LyricsSessionCache {
    static let shared = LyricsSessionCache()

    struct Entry {
        var results: [LyricsProvider: LyricsResult]
        var selected: LyricsProvider?
        var automatic: LyricsProvider?
        var automaticRank: Int
        var searchedPrimary: Bool
        var searchedAll: Bool
    }

    private struct PersistedKey: Equatable {
        let provider: LyricsProvider
        let document: LyricsDocument
    }

    private struct PrefetchRequest {
        let track: Track
        let onSave: @MainActor (CachedTrackLyrics) -> Void
    }

    private var entries: [String: Entry] = [:]
    private var order: [String] = []
    private var lastPersisted: [String: PersistedKey] = [:]
    private let capacity = 24
    private let disk: LyricsDiskStore

    private let maxConcurrentPrefetches = 2
    private var activePrefetches: [String: Task<Void, Never>] = [:]
    private var pendingPrefetches: [PrefetchRequest] = []
    private var pendingPrefetchIDs: Set<String> = []

    private init() {
        let folder = CacheStorage.applicationSupportDirectory(subpath: "LostCloudLyrics")
        disk = LyricsDiskStore(directory: folder, maxEntries: 200)
    }

    func loadEntry(for trackID: String, offlineURL: URL? = nil) async -> Entry? {
        if let cached = entries[trackID] {
            promote(trackID)
            return cached
        }
        let saved: CachedTrackLyrics?
        if let offlineURL, let offlineSaved = await LyricsDiskStore.loadAsync(from: offlineURL) {
            saved = offlineSaved
        } else {
            saved = await disk.loadAsync(for: trackID)
        }
        guard let saved, let provider = LyricsProvider(rawValue: saved.providerID) else { return nil }
        if let cached = entries[trackID] {
            promote(trackID)
            return cached
        }
        let hydrated = Self.hydratedEntry(provider: provider, document: saved.document)
        remember(hydrated, for: trackID)
        lastPersisted[trackID] = PersistedKey(provider: provider, document: saved.document)
        return hydrated
    }

    func cachedLyrics(for trackID: String) async -> CachedTrackLyrics? {
        if let entry = entries[trackID],
           let active = entry.selected ?? entry.automatic,
           case .found(let document) = entry.results[active],
           !document.lines.isEmpty {
            return CachedTrackLyrics(providerID: active.rawValue, document: document, savedAt: Date())
        }
        return await disk.loadAsync(for: trackID)
    }

    private static func hydratedEntry(provider: LyricsProvider, document: LyricsDocument) -> Entry {
        Entry(
            results: [provider: .found(document)],
            selected: provider,
            automatic: provider,
            automaticRank: document.qualityRank,
            searchedPrimary: true,
            searchedAll: false
        )
    }

    private func promote(_ trackID: String) {
        order.removeAll { $0 == trackID }
        order.append(trackID)
    }

    private func remember(_ entry: Entry, for trackID: String) {
        entries[trackID] = entry
        promote(trackID)
        while order.count > capacity {
            let evicted = order.removeFirst()
            entries.removeValue(forKey: evicted)
            lastPersisted.removeValue(forKey: evicted)
        }
    }

    func store(
        _ entry: Entry,
        for trackID: String,
        offlineSink: ((CachedTrackLyrics) -> Void)? = nil
    ) {
        remember(entry, for: trackID)
        guard let active = entry.selected ?? entry.automatic,
              case .found(let document) = entry.results[active] else { return }
        let saved = CachedTrackLyrics(providerID: active.rawValue, document: document, savedAt: Date())
        let key = PersistedKey(provider: active, document: document)
        if lastPersisted[trackID] != key {
            lastPersisted[trackID] = key
            disk.save(saved, for: trackID)
        }
        offlineSink?(saved)
    }

    /// Fetches lyrics in the background alongside offline song downloads, bounded to avoid
    /// flooding lyric providers during batch downloads.
    func prefetch(
        for track: Track,
        hasOfflineLyrics: Bool,
        onSave: @escaping @MainActor (CachedTrackLyrics) -> Void
    ) {
        guard !hasOfflineLyrics else { return }
        let id = track.id
        guard activePrefetches[id] == nil, !pendingPrefetchIDs.contains(id) else { return }
        pendingPrefetchIDs.insert(id)
        pendingPrefetches.append(PrefetchRequest(track: track, onSave: onSave))
        drainPrefetchQueue()
    }

    func cancelPrefetch(for trackID: String) {
        pendingPrefetchIDs.remove(trackID)
        pendingPrefetches.removeAll { $0.track.id == trackID }
        activePrefetches.removeValue(forKey: trackID)?.cancel()
        drainPrefetchQueue()
    }

    func cancelAllPrefetches() {
        pendingPrefetchIDs.removeAll()
        pendingPrefetches.removeAll()
        for task in activePrefetches.values {
            task.cancel()
        }
        activePrefetches.removeAll()
    }

    private func drainPrefetchQueue() {
        while activePrefetches.count < maxConcurrentPrefetches, !pendingPrefetches.isEmpty {
            let request = pendingPrefetches.removeFirst()
            let id = request.track.id
            pendingPrefetchIDs.remove(id)
            let task = Task(priority: .utility) { [weak self] in
                guard let self else { return }
                defer {
                    self.activePrefetches.removeValue(forKey: id)
                    self.drainPrefetchQueue()
                }
                if let existing = await self.cachedLyrics(for: id) {
                    guard !Task.isCancelled else { return }
                    request.onSave(existing)
                    return
                }
                guard !Task.isCancelled else { return }
                guard let fetched = await LyricsLookup.fetchBest(for: request.track),
                      !Task.isCancelled else { return }

                if let existingEntry = self.entries[id],
                   let active = existingEntry.selected ?? existingEntry.automatic,
                   case .found(let existingDoc) = existingEntry.results[active],
                   !existingDoc.lines.isEmpty {
                    let preserved = CachedTrackLyrics(
                        providerID: active.rawValue,
                        document: existingDoc,
                        savedAt: Date()
                    )
                    request.onSave(preserved)
                    return
                }

                if let provider = LyricsProvider(rawValue: fetched.providerID) {
                    let hydrated = Self.hydratedEntry(provider: provider, document: fetched.document)
                    self.store(hydrated, for: id, offlineSink: request.onSave)
                } else {
                    request.onSave(fetched)
                }
            }
            activePrefetches[id] = task
        }
    }
}
